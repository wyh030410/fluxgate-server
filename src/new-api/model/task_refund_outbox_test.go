package model

import (
	"errors"
	"path/filepath"
	"sync"
	"testing"

	"github.com/glebarez/sqlite"
	"github.com/stretchr/testify/require"
	"gorm.io/gorm"
)

func TestTaskRefundOutboxMigrationKeepsStoresIsolatedAndIdempotent(t *testing.T) {
	dir := t.TempDir()
	mainDB, err := gorm.Open(sqlite.Open(filepath.Join(dir, "main.db")), &gorm.Config{})
	require.NoError(t, err)
	logDB, err := gorm.Open(sqlite.Open(filepath.Join(dir, "log.db")), &gorm.Config{})
	require.NoError(t, err)
	mainSQL, err := mainDB.DB()
	require.NoError(t, err)
	logSQL, err := logDB.DB()
	require.NoError(t, err)
	t.Cleanup(func() {
		_ = mainSQL.Close()
		_ = logSQL.Close()
	})
	require.NoError(t, mainDB.AutoMigrate(&Task{}, &TaskRefundObligation{}, &TaskRefundLogOutbox{}))
	require.NoError(t, mainDB.AutoMigrate(&Task{}, &TaskRefundObligation{}, &TaskRefundLogOutbox{}))
	require.NoError(t, logDB.AutoMigrate(&Log{}, &TaskRefundLogReceipt{}))
	require.NoError(t, logDB.AutoMigrate(&Log{}, &TaskRefundLogReceipt{}))

	task := &Task{TaskID: "preexisting-task", Status: TaskStatusFailure}
	require.NoError(t, mainDB.Create(task).Error)
	require.NoError(t, mainDB.Create(&TaskRefundObligation{RefundID: "refund:1", TaskID: task.ID, Quota: 125000, Reason: "timeout", State: "pending"}).Error)
	require.Error(t, mainDB.Create(&TaskRefundObligation{RefundID: "refund:1", TaskID: task.ID + 1, Quota: 1, Reason: "duplicate", State: "pending"}).Error)
	require.NoError(t, mainDB.Create(&TaskRefundLogOutbox{RefundID: "refund:1", State: "pending"}).Error)
	require.Error(t, mainDB.Create(&TaskRefundLogOutbox{RefundID: "refund:1", State: "pending"}).Error)
	require.NoError(t, logDB.Create(&TaskRefundLogReceipt{RefundID: "refund:1"}).Error)
	require.Error(t, logDB.Create(&TaskRefundLogReceipt{RefundID: "refund:1"}).Error)

	var tasks, obligations, outbox, receipts int64
	require.NoError(t, mainDB.Model(&Task{}).Count(&tasks).Error)
	require.NoError(t, mainDB.Model(&TaskRefundObligation{}).Count(&obligations).Error)
	require.NoError(t, mainDB.Model(&TaskRefundLogOutbox{}).Count(&outbox).Error)
	require.NoError(t, logDB.Model(&TaskRefundLogReceipt{}).Count(&receipts).Error)
	require.Equal(t, int64(1), tasks)
	require.Equal(t, int64(1), obligations)
	require.Equal(t, int64(1), outbox)
	require.Equal(t, int64(1), receipts)
	var mainReceipts int64
	require.Error(t, mainDB.Model(&TaskRefundLogReceipt{}).Count(&mainReceipts).Error)
}

func TestCommitTerminalTaskWithRefundObligationRollsBackAndHasOneWinner(t *testing.T) {
	db, err := gorm.Open(sqlite.Open(filepath.Join(t.TempDir(), "refund-cas.db")), &gorm.Config{})
	require.NoError(t, err)
	sqlDB, err := db.DB()
	require.NoError(t, err)
	t.Cleanup(func() { _ = sqlDB.Close() })
	require.NoError(t, db.AutoMigrate(&Task{}, &TaskRefundObligation{}))
	old := DB
	DB = db
	t.Cleanup(func() { DB = old; taskRefundObligationBeforeInsert = nil })
	makeTask := func(id string) *Task {
		task := &Task{TaskID: id, Status: TaskStatusInProgress, PrivateData: TaskPrivateData{TerminalUsagePending: true}}
		require.NoError(t, db.Create(task).Error)
		return task
	}
	failing := makeTask("rollback")
	failing.Status = TaskStatusFailure
	taskRefundObligationBeforeInsert = func() error { return errors.New("injected obligation failure") }
	won, err := CommitTerminalTaskWithRefundObligation(failing, TaskStatusInProgress, &TaskRefundObligation{RefundID: "refund:rollback", Quota: 125000, Reason: "timeout", State: "pending"})
	require.Error(t, err)
	require.False(t, won)
	var reloaded Task
	require.NoError(t, db.First(&reloaded, failing.ID).Error)
	require.Equal(t, TaskStatus(TaskStatusInProgress), reloaded.Status)
	require.True(t, reloaded.PrivateData.TerminalUsagePending)
	var count int64
	require.NoError(t, db.Model(&TaskRefundObligation{}).Count(&count).Error)
	require.Zero(t, count)
	taskRefundObligationBeforeInsert = nil

	racing := makeTask("race")
	var wg sync.WaitGroup
	twins := make(chan bool, 2)
	errs := make(chan error, 2)
	for i := 0; i < 2; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			candidate := *racing
			candidate.Status = TaskStatusFailure
			won, err := CommitTerminalTaskWithRefundObligation(&candidate, TaskStatusInProgress, &TaskRefundObligation{RefundID: "refund:race", Quota: 125000, Reason: "timeout", State: "pending"})
			twins <- won
			errs <- err
		}()
	}
	wg.Wait()
	close(twins)
	close(errs)
	winners := 0
	for won := range twins {
		if won {
			winners++
		}
	}
	for err := range errs {
		require.NoError(t, err)
	}
	require.Equal(t, 1, winners)
	require.NoError(t, db.Model(&TaskRefundObligation{}).Count(&count).Error)
	require.Equal(t, int64(1), count)
}

func TestExecuteWalletTaskRefundMissingUserRollsBack(t *testing.T) {
	path := filepath.Join(t.TempDir(), "missing-user.db")
	db, err := gorm.Open(sqlite.Open(path), &gorm.Config{})
	require.NoError(t, err)
	primarySQL, err := db.DB()
	require.NoError(t, err)
	require.NoError(t, db.AutoMigrate(&Task{}, &TaskRefundObligation{}, &TaskRefundLogOutbox{}, &TaskAccountingReceipt{}, &User{}, &Token{}, &Channel{}))
	old := DB
	DB = db
	t.Cleanup(func() { DB = old; _ = primarySQL.Close() })
	task := &Task{TaskID: "missing-wallet-user", UserId: 404, Quota: 125000, Status: TaskStatusFailure}
	require.NoError(t, db.Create(task).Error)
	require.NoError(t, db.Create(&TaskRefundObligation{RefundID: "refund:missing-user", TaskID: task.ID, Quota: 125000, Reason: "timeout", State: "pending"}).Error)
	err = ExecuteWalletTaskRefund("refund:missing-user")
	require.EqualError(t, err, "refund wallet user not found")
	other, err := gorm.Open(sqlite.Open(path), &gorm.Config{})
	require.NoError(t, err)
	sqlDB, err := other.DB()
	require.NoError(t, err)
	t.Cleanup(func() { _ = sqlDB.Close() })
	var persisted Task
	var obligation TaskRefundObligation
	var outbox int64
	require.NoError(t, other.First(&persisted, task.ID).Error)
	require.NoError(t, other.Where("refund_id = ?", "refund:missing-user").First(&obligation).Error)
	require.NoError(t, other.Model(&TaskRefundLogOutbox{}).Count(&outbox).Error)
	require.Equal(t, 125000, persisted.Quota)
	require.Equal(t, "pending", obligation.State)
	require.Zero(t, outbox)
}

func TestExecuteWalletTaskRefundReversesOnlyPersistedTaskAccounting(t *testing.T) {
	for _, tc := range []struct {
		name           string
		withAccounting bool
	}{
		{name: "only-pre-consumed", withAccounting: false},
		{name: "pre-consumed-and-accounted", withAccounting: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), "wallet-refund.db")
			db, err := gorm.Open(sqlite.Open(path), &gorm.Config{})
			require.NoError(t, err)
			primarySQL, err := db.DB()
			require.NoError(t, err)
			require.NoError(t, db.AutoMigrate(&Task{}, &TaskRefundObligation{}, &TaskRefundLogOutbox{}, &TaskAccountingReceipt{}, &User{}, &Token{}, &Channel{}))
			old := DB
			DB = db
			t.Cleanup(func() { DB = old; _ = primarySQL.Close() })

			// These are post-pre-consume balances. The nonzero statistics are a
			// different request and must survive a refund without an accounting
			// receipt for this task.
			user := &User{Username: "refund-user-" + tc.name, Password: "password", AffCode: "refund-aff-" + tc.name, Quota: 1_875_000, UsedQuota: 5_000, RequestCount: 3}
			channel := &Channel{Name: "refund-channel-" + tc.name, Key: "refund-key-" + tc.name, UsedQuota: 7_000}
			require.NoError(t, db.Create(user).Error)
			require.NoError(t, db.Create(channel).Error)
			token := &Token{UserId: user.Id, Key: "refund-token-" + tc.name, Name: "refund-token", RemainQuota: 1_875_000, UsedQuota: 125_000}
			require.NoError(t, db.Create(token).Error)
			task := &Task{TaskID: "wallet-refund-" + tc.name, UserId: user.Id, ChannelId: channel.Id, Quota: 125_000, Status: TaskStatusFailure, PrivateData: TaskPrivateData{BillingSource: "wallet", TokenId: token.Id}}
			require.NoError(t, db.Create(task).Error)
			if tc.withAccounting {
				require.NoError(t, ApplyTaskAccountingEvent(task.ID, "consume", user.Id, channel.Id, 125_000, 1))
			}
			refundID := "refund:" + tc.name
			require.NoError(t, db.Create(&TaskRefundObligation{RefundID: refundID, TaskID: task.ID, Quota: 125_000, Reason: "timeout", State: "pending"}).Error)

			other, err := gorm.Open(sqlite.Open(path), &gorm.Config{})
			require.NoError(t, err)
			otherSQL, err := other.DB()
			require.NoError(t, err)
			t.Cleanup(func() { _ = otherSQL.Close() })
			require.NoError(t, ExecuteWalletTaskRefund(refundID))
			// A second execution models restart/retry and must be a no-op.
			require.NoError(t, ExecuteWalletTaskRefund(refundID))

			var gotUser User
			var gotChannel Channel
			var gotToken Token
			var gotTask Task
			var gotObligation TaskRefundObligation
			var outbox int64
			require.NoError(t, other.First(&gotUser, user.Id).Error)
			require.NoError(t, other.First(&gotChannel, channel.Id).Error)
			require.NoError(t, other.First(&gotToken, token.Id).Error)
			require.NoError(t, other.First(&gotTask, task.ID).Error)
			require.NoError(t, other.Where("refund_id = ?", refundID).First(&gotObligation).Error)
			require.NoError(t, other.Model(&TaskRefundLogOutbox{}).Where("refund_id = ?", refundID).Count(&outbox).Error)
			require.Equal(t, 2_000_000, gotUser.Quota)
			require.Equal(t, 2_000_000, gotToken.RemainQuota)
			require.Zero(t, gotToken.UsedQuota)
			require.Zero(t, gotTask.Quota)
			require.Equal(t, "completed", gotObligation.State)
			require.Equal(t, int64(1), outbox)
			if tc.withAccounting {
				require.Equal(t, 5_000, gotUser.UsedQuota)
				require.Equal(t, 3, gotUser.RequestCount)
				require.Equal(t, int64(7_000), gotChannel.UsedQuota)
			} else {
				require.Equal(t, 5_000, gotUser.UsedQuota)
				require.Equal(t, 3, gotUser.RequestCount)
				require.Equal(t, int64(7_000), gotChannel.UsedQuota)
			}
		})
	}
}

// TestApplyTaskAccountingEventFileDatabaseContracts exercises the receipt as a
// real cross-connection contract.  In particular, a duplicate key is only
// idempotent for the exact event that originally owned it.
func TestApplyTaskAccountingEventFileDatabaseContracts(t *testing.T) {
	path := filepath.Join(t.TempDir(), "task-accounting.db")
	db, err := gorm.Open(sqlite.Open(path), &gorm.Config{})
	require.NoError(t, err)
	primarySQL, err := db.DB()
	require.NoError(t, err)
	require.NoError(t, db.AutoMigrate(&User{}, &Channel{}, &TaskAccountingReceipt{}))
	old := DB
	DB = db
	t.Cleanup(func() {
		DB = old
		_ = primarySQL.Close()
	})

	userOne := &User{Username: "accounting-u1", Password: "password", AffCode: "accounting-aff-1", UsedQuota: 1_000, RequestCount: 3}
	userTwo := &User{Username: "accounting-u2", Password: "password", AffCode: "accounting-aff-2", UsedQuota: 3_000, RequestCount: 7}
	channelOne := &Channel{Name: "accounting-c1", Key: "key-1", UsedQuota: 2_000}
	channelTwo := &Channel{Name: "accounting-c2", Key: "key-2", UsedQuota: 4_000}
	for _, record := range []any{userOne, userTwo, channelOne, channelTwo} {
		require.NoError(t, db.Create(record).Error)
	}

	other, err := gorm.Open(sqlite.Open(path), &gorm.Config{})
	require.NoError(t, err)
	otherSQL, err := other.DB()
	require.NoError(t, err)
	t.Cleanup(func() { _ = otherSQL.Close() })

	type ledger struct {
		userOne, userTwo       User
		channelOne, channelTwo Channel
		receipts               int64
	}
	readLedger := func() ledger {
		var got ledger
		require.NoError(t, other.First(&got.userOne, userOne.Id).Error)
		require.NoError(t, other.First(&got.userTwo, userTwo.Id).Error)
		require.NoError(t, other.First(&got.channelOne, channelOne.Id).Error)
		require.NoError(t, other.First(&got.channelTwo, channelTwo.Id).Error)
		require.NoError(t, other.Model(&TaskAccountingReceipt{}).Count(&got.receipts).Error)
		return got
	}
	requireLedgerEqual := func(want, got ledger) {
		require.Equal(t, want.userOne.UsedQuota, got.userOne.UsedQuota)
		require.Equal(t, want.userOne.RequestCount, got.userOne.RequestCount)
		require.Equal(t, want.userTwo.UsedQuota, got.userTwo.UsedQuota)
		require.Equal(t, want.userTwo.RequestCount, got.userTwo.RequestCount)
		require.Equal(t, want.channelOne.UsedQuota, got.channelOne.UsedQuota)
		require.Equal(t, want.channelTwo.UsedQuota, got.channelTwo.UsedQuota)
		require.Equal(t, want.receipts, got.receipts)
	}

	require.NoError(t, ApplyTaskAccountingEvent(41, "settled", userOne.Id, channelOne.Id, 125_000, 2))
	afterFirst := readLedger()
	require.Equal(t, 126_000, afterFirst.userOne.UsedQuota)
	require.Equal(t, 5, afterFirst.userOne.RequestCount)
	require.Equal(t, int64(127_000), afterFirst.channelOne.UsedQuota)
	require.Equal(t, 3_000, afterFirst.userTwo.UsedQuota)
	require.Equal(t, 7, afterFirst.userTwo.RequestCount)
	require.Equal(t, int64(4_000), afterFirst.channelTwo.UsedQuota)
	require.Equal(t, int64(1), afterFirst.receipts)

	require.NoError(t, ApplyTaskAccountingEvent(41, "settled", userOne.Id, channelOne.Id, 125_000, 2))
	requireLedgerEqual(afterFirst, readLedger())

	for _, test := range []struct {
		name                        string
		userID, channelID, quota, n int
	}{
		{name: "user", userID: userTwo.Id, channelID: channelOne.Id, quota: 125_000, n: 2},
		{name: "channel", userID: userOne.Id, channelID: channelTwo.Id, quota: 125_000, n: 2},
		{name: "quota", userID: userOne.Id, channelID: channelOne.Id, quota: 125_001, n: 2},
		{name: "request-count", userID: userOne.Id, channelID: channelOne.Id, quota: 125_000, n: 3},
	} {
		t.Run(test.name, func(t *testing.T) {
			err := ApplyTaskAccountingEvent(41, "settled", test.userID, test.channelID, test.quota, test.n)
			require.EqualError(t, err, "task accounting event conflicts with existing receipt")
			requireLedgerEqual(afterFirst, readLedger())
		})
	}

	err = ApplyTaskAccountingEvent(42, "settled", userOne.Id, 987654, 500, 1)
	require.EqualError(t, err, "task accounting channel not found")
	requireLedgerEqual(afterFirst, readLedger())
}
