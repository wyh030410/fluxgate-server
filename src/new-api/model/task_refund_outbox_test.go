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
	require.NoError(t, db.AutoMigrate(&Task{}, &TaskRefundObligation{}, &TaskRefundLogOutbox{}, &User{}, &Token{}, &Channel{}))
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
