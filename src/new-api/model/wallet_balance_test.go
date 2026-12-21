package model

import (
	"fmt"
	"os"
	"sync"
	"testing"
	"time"

	"github.com/QuantumNous/new-api/common"
	"github.com/glebarez/sqlite"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"gorm.io/driver/mysql"
	"gorm.io/driver/postgres"
	"gorm.io/gorm"
	"gorm.io/gorm/schema"
)

func newWalletBalanceMigrationDB(t *testing.T) *gorm.DB {
	t.Helper()
	db, err := gorm.Open(sqlite.Open(":memory:"), &gorm.Config{})
	require.NoError(t, err)
	// SQLite's :memory: database belongs to one physical connection.  Restrict
	// the pool before any schema work so the isolated-mode row, user rows and
	// later barrier transactions cannot silently land in separate databases.
	sqlDB, err := db.DB()
	require.NoError(t, err)
	sqlDB.SetMaxOpenConns(1)
	require.NoError(t, db.AutoMigrate(&User{}, &WalletBalance{}, &WalletCreditReceipt{}, &WalletDebitReceipt{}, &WalletBalanceMigrationBatch{}, &WalletBalanceMigrationEvidence{}))
	return db
}

func TestMigrateLegacyWalletBalancesPreservesAggregateAndIsIdempotent(t *testing.T) {
	db := newWalletBalanceMigrationDB(t)
	users := []User{
		{Username: "legacy-positive", Password: "hash", Status: common.UserStatusEnabled, Quota: 125, AffCode: "legacy-positive"},
		{Username: "legacy-debt", Password: "hash", Status: common.UserStatusEnabled, Quota: -25, AffCode: "legacy-debt"},
	}
	require.NoError(t, db.Create(&users).Error)

	require.NoError(t, MigrateLegacyWalletBalances(db))
	require.NoError(t, MigrateLegacyWalletBalances(db))

	var balances []WalletBalance
	require.NoError(t, db.Order("user_id").Find(&balances).Error)
	require.Len(t, balances, 2)
	assert.Equal(t, 125, balances[0].UnknownLegacyQuota)
	assert.Equal(t, -25, balances[1].UnknownLegacyQuota)
	for _, balance := range balances {
		assert.Zero(t, balance.PlatformRechargeQuota)
		assert.Zero(t, balance.RechargeBonusQuota)
		assert.Zero(t, balance.PlatformGrantQuota)
	}

	var after []User
	require.NoError(t, db.Order("id").Find(&after).Error)
	assert.Equal(t, 125, after[0].Quota)
	assert.Equal(t, -25, after[1].Quota)
}

func TestCreditWalletSourceRequiresCredentialAndConservesBalance(t *testing.T) {
	db := newWalletBalanceMigrationDB(t)
	user := &User{Username: "credited-user", Password: "hash", Status: common.UserStatusEnabled, Quota: 100, AffCode: "credited-user"}
	require.NoError(t, db.Create(user).Error)
	require.NoError(t, MigrateLegacyWalletBalances(db))

	require.NoError(t, db.Transaction(func(tx *gorm.DB) error {
		return CreditWalletSource(tx, user.Id, WalletSourcePlatformRecharge, 40, "payment:verified-001", 0)
	}))

	var balance WalletBalance
	require.NoError(t, db.Where("user_id = ?", user.Id).First(&balance).Error)
	assert.Equal(t, 100, balance.UnknownLegacyQuota)
	assert.Equal(t, 40, balance.PlatformRechargeQuota)
	assert.Zero(t, balance.RechargeBonusQuota)
	assert.Zero(t, balance.PlatformGrantQuota)

	var after User
	require.NoError(t, db.First(&after, user.Id).Error)
	assert.Equal(t, 140, after.Quota)
	assert.Equal(t, after.Quota, balance.UnknownLegacyQuota+balance.PlatformRechargeQuota+balance.RechargeBonusQuota+balance.PlatformGrantQuota)

	err := db.Transaction(func(tx *gorm.DB) error {
		return CreditWalletSource(tx, user.Id, WalletSourcePlatformRecharge, 40, "payment:verified-001", 0)
	})
	require.NoError(t, err, "a matching credential retry must not credit twice")
	require.NoError(t, db.First(&after, user.Id).Error)
	assert.Equal(t, 140, after.Quota)
	err = db.Transaction(func(tx *gorm.DB) error {
		return CreditWalletSource(tx, user.Id, WalletSourcePlatformRecharge, 41, "payment:verified-001", 0)
	})
	require.Error(t, err, "a credential with conflicting facts must be rejected")

	require.NoError(t, db.Transaction(func(tx *gorm.DB) error {
		return CreditWalletSource(tx, user.Id, WalletSourcePlatformGrant, 5, "admin:approval-001", 77)
	}))
	var receipt WalletCreditReceipt
	require.NoError(t, db.Where("credential = ?", "admin:approval-001").First(&receipt).Error)
	assert.Equal(t, user.Id, receipt.UserID)
	assert.Equal(t, WalletSourcePlatformGrant, receipt.Source)
	assert.Equal(t, 77, receipt.OperatorID)
}

func TestRecordIsolatedWalletInitialDoesNotDuplicateNewUserQuota(t *testing.T) {
	db := newWalletBalanceMigrationDB(t)
	require.NoError(t, PrepareWalletLedgerIsolation(db))
	require.NoError(t, EnableWalletLedgerIsolation(db))
	// This matches normal registration: users.quota has already been written as
	// signup plus invitation credit before the provenance rows are recorded.
	user := &User{Username: "new-user-ledger", Password: "hash", Status: common.UserStatusEnabled, Quota: 125, AffCode: "new-user-ledger"}
	require.NoError(t, db.Create(user).Error)
	require.NoError(t, db.Transaction(func(tx *gorm.DB) error {
		if err := RecordIsolatedWalletInitial(tx, user.Id, 100, "registration:1"); err != nil {
			return err
		}
		return RecordIsolatedWalletCredit(tx, user.Id, WalletSourcePlatformGrant, 25, "invitee:1:inviter:2", 0)
	}))
	var balance WalletBalance
	require.NoError(t, db.First(&balance, user.Id).Error)
	assert.Equal(t, 125, balance.PlatformGrantQuota)
	assert.Zero(t, balance.UnknownLegacyQuota)
	assert.Equal(t, user.Quota, balance.PlatformRechargeQuota+balance.RechargeBonusQuota+balance.PlatformGrantQuota+balance.UnknownLegacyQuota)
}

func TestRefundKnownWalletDebitRestoresOriginalSourcesOnce(t *testing.T) {
	db := newWalletBalanceMigrationDB(t)
	require.NoError(t, PrepareWalletLedgerIsolation(db))
	user := &User{Username: "refund-known-sources", Password: "hash", Status: common.UserStatusEnabled, AffCode: "refund-known-sources"}
	require.NoError(t, db.Create(user).Error)
	ledger := WalletLedgerIsolation{DB: db}
	require.NoError(t, ledger.Credit(user.Id, WalletSourcePlatformRecharge, 30, "topup:refund", 0))
	require.NoError(t, ledger.Credit(user.Id, WalletSourcePlatformGrant, 20, "grant:refund", 1))
	require.NoError(t, ledger.ConsumeKnown(user.Id, 40, "billing:refund:reserve"))
	require.NoError(t, db.Transaction(func(tx *gorm.DB) error {
		return RefundKnownWalletDebit(tx, "billing:refund:reserve", "billing:refund:refund")
	}))
	// Stable refund key is a no-op on redelivery.
	require.NoError(t, db.Transaction(func(tx *gorm.DB) error {
		return RefundKnownWalletDebit(tx, "billing:refund:reserve", "billing:refund:refund")
	}))
	var after User
	var balance WalletBalance
	var refunds []WalletDebitRefundReceipt
	require.NoError(t, db.First(&after, user.Id).Error)
	require.NoError(t, db.First(&balance, user.Id).Error)
	require.NoError(t, db.Find(&refunds).Error)
	assert.Equal(t, 50, after.Quota)
	assert.Equal(t, 30, balance.PlatformRechargeQuota)
	assert.Equal(t, 20, balance.PlatformGrantQuota)
	require.Len(t, refunds, 1)
	assert.Equal(t, 30, refunds[0].PlatformRechargeQuota)
	assert.Equal(t, 10, refunds[0].PlatformGrantQuota)
}

func TestRefundKnownWalletDebitAmountCapsSourcesAndRejectsConflict(t *testing.T) {
	db := newWalletBalanceMigrationDB(t)
	require.NoError(t, PrepareWalletLedgerIsolation(db))
	user := &User{Username: "partial-refund", Password: "hash", Status: common.UserStatusEnabled, AffCode: "partial-refund"}
	require.NoError(t, db.Create(user).Error)
	ledger := WalletLedgerIsolation{DB: db}
	require.NoError(t, ledger.Credit(user.Id, WalletSourcePlatformRecharge, 30, "topup:partial", 0))
	require.NoError(t, ledger.Credit(user.Id, WalletSourcePlatformGrant, 20, "grant:partial", 1))
	require.NoError(t, ledger.ConsumeKnown(user.Id, 40, "billing:partial:reserve"))
	require.NoError(t, db.Transaction(func(tx *gorm.DB) error {
		return RefundKnownWalletDebitAmount(tx, "billing:partial:reserve", "billing:partial:settle-refund", 15)
	}))
	// The exact retry is inert, while conflicting parameters and an over-refund
	// leave the committed balance untouched.
	require.NoError(t, db.Transaction(func(tx *gorm.DB) error {
		return RefundKnownWalletDebitAmount(tx, "billing:partial:reserve", "billing:partial:settle-refund", 15)
	}))
	require.Error(t, db.Transaction(func(tx *gorm.DB) error {
		return RefundKnownWalletDebitAmount(tx, "billing:partial:reserve", "billing:partial:settle-refund", 16)
	}))
	require.Error(t, db.Transaction(func(tx *gorm.DB) error {
		return RefundKnownWalletDebitAmount(tx, "billing:partial:reserve", "billing:partial:over-refund", 26)
	}))
	var after User
	var balance WalletBalance
	var refunds []WalletDebitRefundReceipt
	require.NoError(t, db.First(&after, user.Id).Error)
	require.NoError(t, db.First(&balance, user.Id).Error)
	require.NoError(t, db.Find(&refunds).Error)
	assert.Equal(t, 25, after.Quota)
	assert.Equal(t, 5, balance.PlatformRechargeQuota)
	assert.Equal(t, 20, balance.PlatformGrantQuota)
	require.Len(t, refunds, 1)
	assert.Equal(t, 5, refunds[0].PlatformRechargeQuota)
	assert.Equal(t, 10, refunds[0].PlatformGrantQuota)
}

func TestRefundKnownWalletDebitAmountReleasesSourcesInReverseDebitOrder(t *testing.T) {
	db := newWalletBalanceMigrationDB(t)
	require.NoError(t, PrepareWalletLedgerIsolation(db))
	user := &User{Username: "reverse-refund", Password: "hash", Status: common.UserStatusEnabled, AffCode: "reverse-refund"}
	require.NoError(t, db.Create(user).Error)
	ledger := WalletLedgerIsolation{DB: db}

	// D1: the reserve debits paid recharge first and then grant.  A final cost
	// of 10 must release the grant before paid recharge: 4985 / 0 / 29675.
	require.NoError(t, ledger.Credit(user.Id, WalletSourcePlatformRecharge, 4995, "topup:d1", 0))
	require.NoError(t, ledger.Credit(user.Id, WalletSourcePlatformGrant, 29675, "grant:d1", 1))
	require.NoError(t, ledger.ConsumeKnown(user.Id, 34670, "billing:d1:reserve"))
	require.NoError(t, db.Transaction(func(tx *gorm.DB) error {
		return RefundKnownWalletDebitAmount(tx, "billing:d1:reserve", "billing:d1:settle-refund", 34660)
	}))
	// Stable redelivery is inert.
	require.NoError(t, db.Transaction(func(tx *gorm.DB) error {
		return RefundKnownWalletDebitAmount(tx, "billing:d1:reserve", "billing:d1:settle-refund", 34660)
	}))

	var refund WalletDebitRefundReceipt
	var balance WalletBalance
	var after User
	require.NoError(t, db.Where("refund_event_id = ?", "billing:d1:settle-refund").First(&refund).Error)
	require.NoError(t, db.First(&balance, user.Id).Error)
	require.NoError(t, db.First(&after, user.Id).Error)
	assert.Equal(t, 4985, refund.PlatformRechargeQuota)
	assert.Zero(t, refund.RechargeBonusQuota)
	assert.Equal(t, 29675, refund.PlatformGrantQuota)
	assert.Equal(t, 34660, after.Quota)
	assert.Equal(t, 4985, balance.PlatformRechargeQuota)
	assert.Zero(t, balance.RechargeBonusQuota)
	assert.Equal(t, 29675, balance.PlatformGrantQuota)
}

func TestRefundKnownWalletDebitAmountMatchesNegativeDifferenceReceiptVectors(t *testing.T) {
	cases := []struct {
		name               string
		recharge, grant    int
		refund             int
		wantRechargeRefund int
		wantGrantRefund    int
		wantNet            int
	}{
		// Fixed QA receipt vectors, in recharge / recharge_bonus / grant order.
		{name: "D1", recharge: 4995, grant: 29675, refund: 34660, wantRechargeRefund: 4985, wantGrantRefund: 29675, wantNet: 10},
		{name: "G1", recharge: 4995, grant: 29669, refund: 34654, wantRechargeRefund: 4985, wantGrantRefund: 29669, wantNet: 10},
		{name: "G2", recharge: 4995, grant: 29671, refund: 34566, wantRechargeRefund: 4895, wantGrantRefund: 29671, wantNet: 100},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			db := newWalletBalanceMigrationDB(t)
			require.NoError(t, PrepareWalletLedgerIsolation(db))
			user := &User{Username: "negative-diff-" + tc.name, Password: "hash", Status: common.UserStatusEnabled, AffCode: "negative-diff-" + tc.name}
			require.NoError(t, db.Create(user).Error)
			ledger := WalletLedgerIsolation{DB: db}
			require.NoError(t, ledger.Credit(user.Id, WalletSourcePlatformRecharge, tc.recharge, "topup:"+tc.name, 0))
			require.NoError(t, ledger.Credit(user.Id, WalletSourcePlatformGrant, tc.grant, "grant:"+tc.name, 1))
			debitEvent := "billing:" + tc.name + ":reserve"
			refundEvent := "billing:" + tc.name + ":settle-refund"
			require.NoError(t, ledger.ConsumeKnown(user.Id, tc.recharge+tc.grant, debitEvent))
			require.NoError(t, db.Transaction(func(tx *gorm.DB) error {
				return RefundKnownWalletDebitAmount(tx, debitEvent, refundEvent, tc.refund)
			}))

			var refund WalletDebitRefundReceipt
			var balance WalletBalance
			var after User
			require.NoError(t, db.Where("refund_event_id = ?", refundEvent).First(&refund).Error)
			require.NoError(t, db.First(&balance, user.Id).Error)
			require.NoError(t, db.First(&after, user.Id).Error)
			assert.Equal(t, tc.wantRechargeRefund, refund.PlatformRechargeQuota)
			assert.Zero(t, refund.RechargeBonusQuota)
			assert.Equal(t, tc.wantGrantRefund, refund.PlatformGrantQuota)
			assert.Equal(t, tc.refund, after.Quota)
			assert.Equal(t, tc.refund, balance.PlatformRechargeQuota+balance.RechargeBonusQuota+balance.PlatformGrantQuota)
			assert.Equal(t, tc.wantNet, tc.recharge+tc.grant-after.Quota)
		})
	}
}

func TestRefundKnownWalletDebitAmountCapsReverseSourcesAcrossPartialRefunds(t *testing.T) {
	db := newWalletBalanceMigrationDB(t)
	require.NoError(t, PrepareWalletLedgerIsolation(db))
	user := &User{Username: "reverse-refund-caps", Password: "hash", Status: common.UserStatusEnabled, AffCode: "reverse-refund-caps"}
	require.NoError(t, db.Create(user).Error)
	ledger := WalletLedgerIsolation{DB: db}
	require.NoError(t, ledger.Credit(user.Id, WalletSourcePlatformRecharge, 100, "topup:reverse", 0))
	require.NoError(t, ledger.Credit(user.Id, WalletSourceRechargeBonus, 20, "bonus:reverse", 1))
	require.NoError(t, ledger.Credit(user.Id, WalletSourcePlatformGrant, 30, "grant:reverse", 2))
	require.NoError(t, ledger.ConsumeKnown(user.Id, 150, "billing:reverse:reserve"))

	require.NoError(t, db.Transaction(func(tx *gorm.DB) error {
		return RefundKnownWalletDebitAmount(tx, "billing:reverse:reserve", "billing:reverse:first", 35)
	}))
	require.NoError(t, db.Transaction(func(tx *gorm.DB) error {
		return RefundKnownWalletDebitAmount(tx, "billing:reverse:reserve", "billing:reverse:second", 65)
	}))
	// A third refund cannot cross the debit cap and leaves all buckets intact.
	require.Error(t, db.Transaction(func(tx *gorm.DB) error {
		return RefundKnownWalletDebitAmount(tx, "billing:reverse:reserve", "billing:reverse:over", 51)
	}))

	var refunds []WalletDebitRefundReceipt
	var balance WalletBalance
	require.NoError(t, db.Where("debit_event_id = ?", "billing:reverse:reserve").Order("refund_event_id").Find(&refunds).Error)
	require.NoError(t, db.First(&balance, user.Id).Error)
	require.Len(t, refunds, 2)
	// First 35: 30 grant + 5 bonus.  Second 65: remaining 15 bonus + 50 recharge.
	assert.Equal(t, 0, refunds[0].PlatformRechargeQuota)
	assert.Equal(t, 5, refunds[0].RechargeBonusQuota)
	assert.Equal(t, 30, refunds[0].PlatformGrantQuota)
	assert.Equal(t, 50, refunds[1].PlatformRechargeQuota)
	assert.Equal(t, 15, refunds[1].RechargeBonusQuota)
	assert.Zero(t, refunds[1].PlatformGrantQuota)
	assert.Equal(t, 50, balance.PlatformRechargeQuota)
	assert.Equal(t, 20, balance.RechargeBonusQuota)
	assert.Equal(t, 30, balance.PlatformGrantQuota)
}

func TestRebuildLegacyWalletBalancesClassifiesOnlyProvenResidual(t *testing.T) {
	db := newWalletBalanceMigrationDB(t)
	users := []User{
		{Username: "spent-recharge", Password: "hash", Status: common.UserStatusEnabled, Quota: 70, AffCode: "spent-recharge"},
		{Username: "incomplete-history", Password: "hash", Status: common.UserStatusEnabled, Quota: 70, AffCode: "incomplete-history"},
		{Username: "proven-mixed", Password: "hash", Status: common.UserStatusEnabled, Quota: 55, AffCode: "proven-mixed"},
	}
	require.NoError(t, db.Create(&users).Error)
	evidence := []LegacyWalletEvidence{
		{EventID: "pay-1", UserID: users[0].Id, Source: WalletSourcePlatformRecharge, Direction: WalletEvidenceCredit, Quota: 100, Credential: "topup:pay-1", OccurredAt: 1},
		{EventID: "use-1", UserID: users[0].Id, Source: WalletSourcePlatformRecharge, Direction: WalletEvidenceDebit, Quota: 30, Credential: "consume:use-1", OccurredAt: 2},
		// The second user has a provable credit but missing later debit evidence;
		// its reconstructed amount cannot equal the ledger balance and stays unknown.
		{EventID: "pay-2", UserID: users[1].Id, Source: WalletSourcePlatformRecharge, Direction: WalletEvidenceCredit, Quota: 100, Credential: "topup:pay-2", OccurredAt: 1},
		{EventID: "pay-3", UserID: users[2].Id, Source: WalletSourcePlatformRecharge, Direction: WalletEvidenceCredit, Quota: 50, Credential: "topup:pay-3", OccurredAt: 1},
		{EventID: "grant-3", UserID: users[2].Id, Source: WalletSourcePlatformGrant, Direction: WalletEvidenceCredit, Quota: 10, Credential: "admin:grant-3", OccurredAt: 2},
		{EventID: "use-3", UserID: users[2].Id, Source: WalletSourcePlatformGrant, Direction: WalletEvidenceDebit, Quota: 5, Credential: "consume:use-3", OccurredAt: 3},
	}
	require.NoError(t, RebuildLegacyWalletBalances(db, "batch-proven", evidence))

	var balances []WalletBalance
	require.NoError(t, db.Order("user_id").Find(&balances).Error)
	require.Len(t, balances, 3)
	assert.Equal(t, 70, balances[0].PlatformRechargeQuota)
	assert.Zero(t, balances[0].UnknownLegacyQuota)
	assert.Equal(t, 70, balances[1].UnknownLegacyQuota)
	assert.Zero(t, balances[1].PlatformRechargeQuota)
	assert.Equal(t, 50, balances[2].PlatformRechargeQuota)
	assert.Equal(t, 5, balances[2].PlatformGrantQuota)
	assert.Zero(t, balances[2].UnknownLegacyQuota)
}

func TestRebuildLegacyWalletBalancesIsIdempotentAndRollsBackBadEvidence(t *testing.T) {
	db := newWalletBalanceMigrationDB(t)
	user := &User{Username: "rebuild-repeat", Password: "hash", Status: common.UserStatusEnabled, Quota: 20, AffCode: "rebuild-repeat"}
	require.NoError(t, db.Create(user).Error)
	valid := []LegacyWalletEvidence{{EventID: "credit", UserID: user.Id, Source: WalletSourceRechargeBonus, Direction: WalletEvidenceCredit, Quota: 20, Credential: "invite:credit", OccurredAt: 1}}
	require.NoError(t, RebuildLegacyWalletBalances(db, "batch-repeat", valid))
	require.NoError(t, RebuildLegacyWalletBalances(db, "batch-repeat", valid))
	var count int64
	require.NoError(t, db.Model(&WalletBalanceMigrationEvidence{}).Where("batch_id = ?", "batch-repeat").Count(&count).Error)
	assert.Equal(t, int64(1), count)

	err := RebuildLegacyWalletBalances(db, "batch-rollback", []LegacyWalletEvidence{
		{EventID: "good", UserID: user.Id, Source: WalletSourceRechargeBonus, Direction: WalletEvidenceCredit, Quota: 20, Credential: "invite:good", OccurredAt: 1},
		{EventID: "bad", UserID: user.Id, Source: WalletSourceRechargeBonus, Direction: WalletEvidenceDebit, Quota: -1, Credential: "consume:bad", OccurredAt: 2},
	})
	require.Error(t, err)
	require.NoError(t, db.Model(&WalletBalanceMigrationEvidence{}).Where("batch_id = ?", "batch-rollback").Count(&count).Error)
	assert.Zero(t, count, "a rejected batch must not leave partial evidence")
}

func TestDebitKnownWalletSourcesIsAtomicAndLeavesUnknownUntouched(t *testing.T) {
	db := newWalletBalanceMigrationDB(t)
	user := &User{Username: "known-debit", Password: "hash", Status: common.UserStatusEnabled, Quota: 100, AffCode: "known-debit"}
	require.NoError(t, db.Create(user).Error)
	require.NoError(t, db.Create(&WalletBalance{UserID: user.Id, PlatformRechargeQuota: 40, RechargeBonusQuota: 20, PlatformGrantQuota: 10, UnknownLegacyQuota: 30}).Error)

	require.NoError(t, db.Transaction(func(tx *gorm.DB) error {
		return DebitKnownWalletSources(tx, user.Id, 55, "consume:known-55")
	}))
	var balance WalletBalance
	require.NoError(t, db.First(&balance, user.Id).Error)
	assert.Zero(t, balance.PlatformRechargeQuota)
	assert.Equal(t, 5, balance.RechargeBonusQuota)
	assert.Equal(t, 10, balance.PlatformGrantQuota)
	assert.Equal(t, 30, balance.UnknownLegacyQuota, "unknown legacy balance must never be spent")
	var after User
	require.NoError(t, db.First(&after, user.Id).Error)
	assert.Equal(t, 45, after.Quota)

	// The same stable event is a retry, not a second debit.
	require.NoError(t, db.Transaction(func(tx *gorm.DB) error { return DebitKnownWalletSources(tx, user.Id, 55, "consume:known-55") }))
	require.NoError(t, db.First(&after, user.Id).Error)
	assert.Equal(t, 45, after.Quota)

	// A failed debit cannot leave a receipt or partially consume buckets.
	err := db.Transaction(func(tx *gorm.DB) error { return DebitKnownWalletSources(tx, user.Id, 16, "consume:too-much") })
	require.Error(t, err)
	require.NoError(t, db.First(&balance, user.Id).Error)
	assert.Equal(t, 5, balance.RechargeBonusQuota)
	assert.Equal(t, 10, balance.PlatformGrantQuota)
	var receipts int64
	require.NoError(t, db.Model(&WalletDebitReceipt{}).Where("event_id = ?", "consume:too-much").Count(&receipts).Error)
	assert.Zero(t, receipts)
}

func TestWalletLedgerIsolationCreditsNormalSourcesAndReconcilesConsumption(t *testing.T) {
	db := newWalletBalanceMigrationDB(t)
	ledger := WalletLedgerIsolation{DB: db}
	require.NoError(t, PrepareWalletLedgerIsolation(db))
	user := &User{Username: "ledger-entrypoints", Password: "hash", Status: common.UserStatusEnabled, AffCode: "ledger-entrypoints"}
	require.NoError(t, db.Create(user).Error)

	// These are the explicit-isolation equivalents of a settled top-up, a
	// top-up bonus, and registration/invitation/administrator grants.
	require.NoError(t, ledger.Credit(user.Id, WalletSourcePlatformRecharge, 100, "topup:order-1", 0))
	require.NoError(t, ledger.Credit(user.Id, WalletSourceRechargeBonus, 20, "topup-bonus:order-1", 0))
	require.NoError(t, ledger.Credit(user.Id, WalletSourcePlatformGrant, 5, "registration:user-1", 9))
	require.NoError(t, ledger.Credit(user.Id, WalletSourcePlatformGrant, 7, "invite:user-1", 9))
	require.NoError(t, ledger.Credit(user.Id, WalletSourcePlatformGrant, 3, "admin:grant-1", 77))
	// Stable credentials make callback retries harmless.
	require.NoError(t, ledger.Credit(user.Id, WalletSourcePlatformRecharge, 100, "topup:order-1", 0))
	require.NoError(t, ledger.ConsumeKnown(user.Id, 112, "consume:request-1"))
	require.NoError(t, ledger.ConsumeKnown(user.Id, 112, "consume:request-1"))

	var userAfter User
	var balance WalletBalance
	require.NoError(t, db.First(&userAfter, user.Id).Error)
	require.NoError(t, db.First(&balance, user.Id).Error)
	assert.Equal(t, 23, userAfter.Quota)
	assert.Zero(t, balance.PlatformRechargeQuota)
	assert.Equal(t, 8, balance.RechargeBonusQuota)
	assert.Equal(t, 15, balance.PlatformGrantQuota)
	assert.Equal(t, userAfter.Quota, balance.PlatformRechargeQuota+balance.RechargeBonusQuota+balance.PlatformGrantQuota+balance.UnknownLegacyQuota)

	// A bad source or failed consumption rolls back without changing the total.
	err := ledger.Credit(user.Id, WalletSourceUnknownLegacy, 1, "unknown:must-not-credit", 0)
	require.Error(t, err)
	err = ledger.ConsumeKnown(user.Id, 24, "consume:over-known")
	require.Error(t, err)
	require.NoError(t, db.First(&userAfter, user.Id).Error)
	assert.Equal(t, 23, userAfter.Quota)
}

func TestWalletLedgerIsolationConcurrentCredentialRetryAndRollback(t *testing.T) {
	db := newWalletBalanceMigrationDB(t)
	// SQLite in-memory databases are connection-local.  A single connection
	// keeps this isolated fixture shared while the callers are concurrent.
	sqlDB, err := db.DB()
	require.NoError(t, err)
	sqlDB.SetMaxOpenConns(1)
	ledger := WalletLedgerIsolation{DB: db}
	require.NoError(t, PrepareWalletLedgerIsolation(db))
	user := &User{Username: "ledger-concurrent", Password: "hash", Status: common.UserStatusEnabled, AffCode: "ledger-concurrent"}
	require.NoError(t, db.Create(user).Error)

	var wg sync.WaitGroup
	errs := make(chan error, 5)
	for range 5 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			errs <- ledger.Credit(user.Id, WalletSourcePlatformRecharge, 40, "topup:concurrent-retry", 0)
		}()
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		require.NoError(t, err)
	}

	var after User
	var balance WalletBalance
	require.NoError(t, db.First(&after, user.Id).Error)
	require.NoError(t, db.First(&balance, user.Id).Error)
	assert.Equal(t, 40, after.Quota)
	assert.Equal(t, 40, balance.PlatformRechargeQuota)
	var receipts int64
	require.NoError(t, db.Model(&WalletCreditReceipt{}).Where("credential = ?", "topup:concurrent-retry").Count(&receipts).Error)
	assert.Equal(t, int64(1), receipts)

	// A failed debit is entirely rolled back: neither the balance nor a retry
	// receipt is committed, so a later valid request can still settle once.
	err = ledger.ConsumeKnown(user.Id, 41, "consume:rollback")
	require.Error(t, err)
	require.NoError(t, db.First(&after, user.Id).Error)
	assert.Equal(t, 40, after.Quota)
	require.NoError(t, ledger.ConsumeKnown(user.Id, 40, "consume:rollback"))
	require.NoError(t, db.First(&after, user.Id).Error)
	assert.Zero(t, after.Quota)
}

// TestWalletLedgerIsolationMigrationBusinessInterleaving is deliberately a
// separate barrier test from the database matrix below.  It exercises the
// normal top-up settlement helper and the public isolated debit adapter while
// a legacy reconstruction for the same user is waiting at a synchronization
// barrier.  The two orders model a worker observing the migration before or
// after the business transaction commits; retrying either operation must not
// create a second source event, debit receipt, or migration batch.
func TestWalletLedgerIsolationMigrationBusinessInterleaving(t *testing.T) {
	db := newWalletBalanceMigrationDB(t)
	sqlDB, err := db.DB()
	require.NoError(t, err)
	// An in-memory SQLite database is connection-local.  One connection also
	// makes the barriers deterministic rather than turning the test into a
	// flaky SQLITE_BUSY race.
	sqlDB.SetMaxOpenConns(1)
	require.NoError(t, PrepareWalletLedgerIsolation(db))
	require.NoError(t, EnableWalletLedgerIsolation(db))

	for _, tc := range []struct {
		name           string
		migrationFirst bool
		failThenRetry  bool
	}{
		{name: "business-commits-before-migration"},
		{name: "migration-commits-before-business", migrationFirst: true},
		{name: "failed-migration-retries-before-business", migrationFirst: true, failThenRetry: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			user := &User{Username: "interleave-" + tc.name, Password: "hash", Status: common.UserStatusEnabled, Quota: 100, AffCode: "interleave-" + tc.name}
			require.NoError(t, db.Create(user).Error)
			batchID := "batch:" + tc.name
			ledger := WalletLedgerIsolation{DB: db}

			migrationEvidence := []LegacyWalletEvidence{
				{EventID: "legacy-credit:" + tc.name, UserID: user.Id, Source: WalletSourcePlatformRecharge, Direction: WalletEvidenceCredit, Quota: 100, Credential: "legacy-credit:" + tc.name, OccurredAt: 1},
			}
			if !tc.migrationFirst {
				migrationEvidence = append(migrationEvidence, LegacyWalletEvidence{EventID: "topup:" + tc.name, UserID: user.Id, Source: WalletSourcePlatformRecharge, Direction: WalletEvidenceCredit, Quota: 20, Credential: "topup:" + tc.name, OccurredAt: 2})
			}

			business := func() error {
				return db.Transaction(func(tx *gorm.DB) error {
					return creditTopUpWithLedger(tx, &TopUp{UserId: user.Id, TradeNo: "topup:" + tc.name}, 20, nil)
				})
			}
			consume := func() error { return ledger.ConsumeKnown(user.Id, 30, "consume:"+tc.name) }
			migrate := func() error { return RebuildLegacyWalletBalances(db, batchID, migrationEvidence) }

			if tc.failThenRetry {
				err := RebuildLegacyWalletBalances(db, batchID, []LegacyWalletEvidence{{EventID: "bad:" + tc.name, UserID: user.Id, Source: WalletSourcePlatformRecharge, Direction: WalletEvidenceCredit, Quota: 0, Credential: "bad", OccurredAt: 1}})
				require.Error(t, err)
				var batches int64
				require.NoError(t, db.Model(&WalletBalanceMigrationBatch{}).Where("batch_id = ?", batchID).Count(&batches).Error)
				assert.Zero(t, batches, "a rejected migration must not leave a batch marker behind")
			}

			// Both workers are started before either is permitted to commit.  The
			// explicit release order makes both interleavings reproducible on all
			// supported engines without depending on scheduler timing.
			ready := make(chan struct{}, 2)
			firstGate, secondGate := make(chan struct{}), make(chan struct{})
			firstDone, secondDone := make(chan error, 1), make(chan error, 1)
			businessAndConsume := func() error {
				if err := business(); err != nil {
					return err
				}
				return consume()
			}
			first, second := migrate, businessAndConsume
			if !tc.migrationFirst {
				// A top-up can settle before the migration.  The old opening
				// balance remains unknown in this ordering and must not become
				// spendable merely because a later reconstruction saw matching
				// evidence.
				first, second = business, migrate
			}
			go func() { ready <- struct{}{}; <-firstGate; firstDone <- first() }()
			go func() { ready <- struct{}{}; <-secondGate; secondDone <- second() }()
			<-ready
			<-ready
			close(firstGate)
			require.NoError(t, <-firstDone)
			close(secondGate)
			require.NoError(t, <-secondDone)
			if !tc.migrationFirst {
				require.ErrorIs(t, consume(), ErrWalletSourceInvalid)
			}

			// Retrying a completed migration and its stable debit key must be a
			// no-op.  Business-first evidence contains the business events; for
			// migration-first the transaction has already mirrored its source.
			require.NoError(t, migrate())
			if tc.migrationFirst {
				require.NoError(t, consume())
			}

			var after User
			var balance WalletBalance
			require.NoError(t, db.First(&after, user.Id).Error)
			require.NoError(t, db.First(&balance, user.Id).Error)
			expectedQuota := 90
			expectedRecharge, expectedUnknown := 90, 0
			if !tc.migrationFirst {
				expectedQuota = 120
				expectedRecharge, expectedUnknown = 20, 100
			}
			assert.Equal(t, expectedQuota, after.Quota)
			assert.Equal(t, after.Quota, balance.PlatformRechargeQuota+balance.RechargeBonusQuota+balance.PlatformGrantQuota+balance.UnknownLegacyQuota)
			assert.Equal(t, expectedRecharge, balance.PlatformRechargeQuota)
			assert.Equal(t, expectedUnknown, balance.UnknownLegacyQuota)

			var debitReceipts []WalletDebitReceipt
			var creditReceipts []WalletCreditReceipt
			var events []WalletBalanceMigrationEvidence
			var batches []WalletBalanceMigrationBatch
			require.NoError(t, db.Find(&debitReceipts).Error)
			require.NoError(t, db.Find(&creditReceipts).Error)
			require.NoError(t, db.Find(&events).Error)
			require.NoError(t, db.Find(&batches).Error)
			debitCount, creditCount, eventCount, batchCount := 0, 0, 0, 0
			for _, receipt := range debitReceipts {
				if receipt.EventID == "consume:"+tc.name {
					debitCount++
				}
			}
			for _, receipt := range creditReceipts {
				if receipt.Credential == "topup:topup:"+tc.name {
					creditCount++
				}
			}
			for _, event := range events {
				if event.BatchID == batchID {
					eventCount++
				}
			}
			for _, batch := range batches {
				if batch.BatchID == batchID {
					batchCount++
				}
			}
			expectedDebitCount, expectedCreditCount := 1, 1
			if !tc.migrationFirst {
				expectedDebitCount, expectedCreditCount = 0, 1
			}
			assert.Equal(t, expectedDebitCount, debitCount)
			assert.Equal(t, expectedCreditCount, creditCount)
			assert.Equal(t, 1, batchCount)
			if tc.migrationFirst {
				assert.Equal(t, 1, eventCount)
			} else {
				assert.Equal(t, 2, eventCount)
			}
		})
	}
}

// TEST_MYSQL_DSN and TEST_POSTGRES_DSN must name empty, disposable databases.
// Every external run receives a unique prefix and drops only that prefix's
// tables; this is the repository-wide database matrix convention.
func TestWalletLedgerIsolationDatabaseMatrix(t *testing.T) {
	for _, dialect := range []string{"sqlite", "mysql", "postgres"} {
		t.Run(dialect, func(t *testing.T) {
			var driver gorm.Dialector
			switch dialect {
			case "sqlite":
				driver = sqlite.Open(":memory:")
			case "mysql":
				dsn := os.Getenv("TEST_MYSQL_DSN")
				if dsn == "" {
					t.Skip("TEST_MYSQL_DSN is not configured")
				}
				driver = mysql.Open(dsn)
			case "postgres":
				dsn := os.Getenv("TEST_POSTGRES_DSN")
				if dsn == "" {
					t.Skip("TEST_POSTGRES_DSN is not configured")
				}
				driver = postgres.New(postgres.Config{DSN: dsn, PreferSimpleProtocol: true})
			}
			// MySQL limits identifiers to 64 bytes and GORM appends index names.
			// Keep the per-run prefix bounded while retaining a unique, isolated
			// namespace for all three engines.
			prefix := fmt.Sprintf("wl%x_", time.Now().UnixNano())
			db, err := gorm.Open(driver, &gorm.Config{NamingStrategy: schema.NamingStrategy{TablePrefix: prefix}})
			require.NoError(t, err)
			sqlDB, err := db.DB()
			require.NoError(t, err)
			t.Cleanup(func() {
				assert.NoError(t, db.Migrator().DropTable(&WalletBalanceMigrationEvidence{}, &WalletBalanceMigrationBatch{}, &WalletDebitRefundReceipt{}, &WalletDebitReceipt{}, &WalletCreditReceipt{}, &WalletBalance{}, &User{}))
				assert.NoError(t, sqlDB.Close())
			})
			require.NoError(t, db.AutoMigrate(&User{}))
			require.NoError(t, PrepareWalletLedgerIsolation(db))
			ledger := WalletLedgerIsolation{DB: db}
			user := &User{Username: "matrix-" + dialect, Password: "hash", Status: common.UserStatusEnabled, AffCode: "matrix-" + dialect}
			require.NoError(t, db.Create(user).Error)
			// Exercise the public isolated business adapter, not the lower-level
			// transaction functions directly.
			require.NoError(t, ledger.Credit(user.Id, WalletSourcePlatformRecharge, 30, "topup:"+dialect, 0))
			require.NoError(t, ledger.Credit(user.Id, WalletSourcePlatformGrant, 10, "admin:"+dialect, 1))
			require.NoError(t, ledger.ConsumeKnown(user.Id, 35, "consume:"+dialect))
			var balance WalletBalance
			var after User
			require.NoError(t, db.First(&balance, user.Id).Error)
			require.NoError(t, db.First(&after, user.Id).Error)
			assert.Equal(t, 5, after.Quota)
			assert.Equal(t, 5, balance.PlatformGrantQuota)
			assert.Equal(t, after.Quota, balance.PlatformRechargeQuota+balance.RechargeBonusQuota+balance.PlatformGrantQuota+balance.UnknownLegacyQuota)
		})
	}
}

// TestWalletLedgerIsolationMySQLMigrationBusinessBarrier uses two independent
// MySQL connections. The migration holds the user snapshot lock while the
// normal top-up/debit transaction attempts to proceed; after release, both
// commit in the same lock order and a stale new batch cannot replace the live
// buckets. TEST_MYSQL_DSN must point at a disposable database.
func TestWalletLedgerIsolationMySQLMigrationBusinessBarrier(t *testing.T) {
	dsn := os.Getenv("TEST_MYSQL_DSN")
	if dsn == "" {
		t.Skip("TEST_MYSQL_DSN is not configured")
	}
	prefix := fmt.Sprintf("wlb%x_", time.Now().UnixNano())
	naming := schema.NamingStrategy{TablePrefix: prefix}
	dbOne, err := gorm.Open(mysql.Open(dsn), &gorm.Config{NamingStrategy: naming})
	require.NoError(t, err)
	dbTwo, err := gorm.Open(mysql.Open(dsn), &gorm.Config{NamingStrategy: naming})
	require.NoError(t, err)
	sqlOne, err := dbOne.DB()
	require.NoError(t, err)
	sqlTwo, err := dbTwo.DB()
	require.NoError(t, err)
	oldMainType, oldLogType := common.MainDatabaseType(), common.LogDatabaseType()
	common.SetDatabaseTypes(common.DatabaseTypeMySQL, common.DatabaseTypeMySQL)
	t.Cleanup(func() {
		common.SetDatabaseTypes(oldMainType, oldLogType)
		assert.NoError(t, dbOne.Migrator().DropTable(&RelayIdempotencyReceipt{}, &WalletBusinessReceipt{}, &WalletLedgerIsolationMode{}, &WalletBalanceMigrationEvidence{}, &WalletBalanceMigrationBatch{}, &WalletDebitRefundReceipt{}, &WalletDebitReceipt{}, &WalletCreditReceipt{}, &WalletBalance{}, &User{}))
		assert.NoError(t, sqlOne.Close())
		assert.NoError(t, sqlTwo.Close())
	})
	require.NoError(t, dbOne.AutoMigrate(&User{}))
	require.NoError(t, PrepareWalletLedgerIsolation(dbOne))
	require.NoError(t, EnableWalletLedgerIsolation(dbOne))
	user := &User{Username: "mysql-wallet-barrier", Password: "hash", Status: common.UserStatusEnabled, Quota: 100, AffCode: "mysql-wallet-barrier"}
	require.NoError(t, dbOne.Create(user).Error)

	snapshotTaken := make(chan struct{})
	releaseMigration := make(chan struct{})
	var snapshotOnce sync.Once
	const callbackName = "wallet_mysql_migration_snapshot_barrier"
	require.NoError(t, dbOne.Callback().Query().After("gorm:query").Register(callbackName, func(tx *gorm.DB) {
		if tx.Statement != nil && tx.Statement.Table == prefix+"users" {
			snapshotOnce.Do(func() {
				close(snapshotTaken)
				<-releaseMigration
			})
		}
	}))
	t.Cleanup(func() { _ = dbOne.Callback().Query().Remove(callbackName) })

	evidence := []LegacyWalletEvidence{{EventID: "legacy:mysql", UserID: user.Id, Source: WalletSourcePlatformRecharge, Direction: WalletEvidenceCredit, Quota: 100, Credential: "legacy:mysql", OccurredAt: 1}}
	migrationDone := make(chan error, 1)
	go func() { migrationDone <- RebuildLegacyWalletBalances(dbOne, "batch:mysql-lock", evidence) }()
	<-snapshotTaken

	businessDone := make(chan error, 1)
	go func() {
		ledger := WalletLedgerIsolation{DB: dbTwo}
		if err := ledger.Credit(user.Id, WalletSourcePlatformRecharge, 20, "topup:mysql-lock", 0); err != nil {
			businessDone <- err
			return
		}
		businessDone <- ledger.ConsumeKnown(user.Id, 30, "consume:mysql-lock")
	}()
	select {
	case err := <-businessDone:
		t.Fatalf("business write escaped migration snapshot lock: %v", err)
	case <-time.After(150 * time.Millisecond):
	}
	close(releaseMigration)
	require.NoError(t, <-migrationDone)
	require.NoError(t, <-businessDone)
	require.NoError(t, RebuildLegacyWalletBalances(dbOne, "batch:mysql-lock", evidence), "same batch retry is inert")
	require.NoError(t, RebuildLegacyWalletBalances(dbOne, "batch:mysql-stale", evidence), "new stale batch preserves live buckets")

	err = RebuildLegacyWalletBalances(dbOne, "batch:mysql-retry", []LegacyWalletEvidence{{EventID: "bad:mysql", UserID: user.Id, Source: WalletSourcePlatformRecharge, Direction: WalletEvidenceCredit, Credential: "bad:mysql", OccurredAt: 1}})
	require.Error(t, err)
	require.NoError(t, RebuildLegacyWalletBalances(dbOne, "batch:mysql-retry", evidence))

	var after User
	var balance WalletBalance
	var credits []WalletCreditReceipt
	var debits []WalletDebitReceipt
	require.NoError(t, dbOne.First(&after, user.Id).Error)
	require.NoError(t, dbOne.First(&balance, user.Id).Error)
	require.NoError(t, dbOne.Where("user_id = ?", user.Id).Find(&credits).Error)
	require.NoError(t, dbOne.Where("user_id = ?", user.Id).Find(&debits).Error)
	assert.Equal(t, 90, after.Quota)
	assert.Equal(t, 90, balance.PlatformRechargeQuota)
	assert.Zero(t, balance.RechargeBonusQuota)
	assert.Zero(t, balance.PlatformGrantQuota)
	assert.Equal(t, after.Quota, balance.PlatformRechargeQuota+balance.RechargeBonusQuota+balance.PlatformGrantQuota+balance.UnknownLegacyQuota)
	require.Len(t, credits, 1)
	require.Len(t, debits, 1)
}
