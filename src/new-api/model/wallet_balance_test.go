package model

import (
	"testing"

	"github.com/QuantumNous/new-api/common"
	"github.com/glebarez/sqlite"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"gorm.io/gorm"
)

func newWalletBalanceMigrationDB(t *testing.T) *gorm.DB {
	t.Helper()
	db, err := gorm.Open(sqlite.Open(":memory:"), &gorm.Config{})
	require.NoError(t, err)
	require.NoError(t, db.AutoMigrate(&User{}, &WalletBalance{}, &WalletCreditReceipt{}))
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
