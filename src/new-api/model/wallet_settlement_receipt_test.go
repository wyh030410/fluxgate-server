package model

import (
	"errors"
	"sync"
	"testing"

	"github.com/stretchr/testify/require"
)

func TestSettleWalletRequestIsAtomicAndIdempotent(t *testing.T) {
	truncateTables(t)
	require.NoError(t, DB.Exec("DELETE FROM wallet_settlement_receipts").Error)
	require.NoError(t, DB.Create(&User{Id: 9101, Username: "receipt-user", Quota: 100}).Error)
	var wg sync.WaitGroup
	errs := make(chan error, 5)
	for range 5 {
		wg.Go(func() { _, err := SettleWalletRequest(9101, "request-1", 30); errs <- err })
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		require.NoError(t, err)
	}
	quota, err := GetUserQuota(9101, false)
	require.NoError(t, err)
	require.Equal(t, 70, quota)
	_, err = SettleWalletRequest(9101, "request-1", 31)
	require.Error(t, err)
}

func TestSettleWalletRequestRollsBackBeforeCommitAndRetries(t *testing.T) {
	truncateTables(t)
	require.NoError(t, DB.Exec("DELETE FROM wallet_settlement_receipts").Error)
	require.NoError(t, DB.Create(&User{Id: 9102, Username: "retry-user", Quota: 100}).Error)
	walletSettlementBeforeCommit = func() error { return errors.New("injected failure") }
	t.Cleanup(func() { walletSettlementBeforeCommit = nil })
	_, err := SettleWalletRequest(9102, "request-retry", 40)
	require.Error(t, err)
	quota, err := GetUserQuota(9102, false)
	require.NoError(t, err)
	require.Equal(t, 100, quota)
	walletSettlementBeforeCommit = nil
	_, err = SettleWalletRequest(9102, "request-retry", 40)
	require.NoError(t, err)
	quota, err = GetUserQuota(9102, false)
	require.NoError(t, err)
	require.Equal(t, 60, quota)
}

func TestSettleWalletRequestPersistsPartialPaymentAndOutstanding(t *testing.T) {
	truncateTables(t)
	require.NoError(t, DB.Exec("DELETE FROM wallet_settlement_receipts").Error)
	require.NoError(t, DB.Create(&User{Id: 9103, Username: "partial-wallet-user", Quota: 20}).Error)

	first, err := SettleWalletRequest(9103, "request-partial", 50)
	require.NoError(t, err)
	require.Equal(t, 50, first.Due)
	require.Equal(t, 20, first.Charged)
	require.Equal(t, 20, first.WalletCharged)
	require.Equal(t, 30, first.Outstanding)
	quota, err := GetUserQuota(9103, false)
	require.NoError(t, err)
	require.Zero(t, quota)

	retry, err := SettleWalletRequest(9103, "request-partial", 50)
	require.NoError(t, err)
	require.Equal(t, first.Id, retry.Id)
	_, err = SettleWalletRequest(9103, "request-partial", 51)
	require.Error(t, err)
	quota, err = GetUserQuota(9103, false)
	require.NoError(t, err)
	require.Zero(t, quota)
}

func TestSettleSubscriptionWalletRequestDefaultsToOutstanding(t *testing.T) {
	truncateTables(t)
	require.NoError(t, DB.Create(&User{Id: 9320, Username: "sub-user", Quota: 5000}).Error)
	require.NoError(t, DB.Create(&UserSubscription{Id: 9320, UserId: 9320, AmountTotal: 11, AmountUsed: 0}).Error)
	r, err := SettleSubscriptionWalletRequest(SubscriptionWalletSettlementParams{UserID: 9320, RequestID: "due-3320", SubscriptionID: 9320, Due: 3320})
	require.NoError(t, err)
	require.Equal(t, int64(11), r.SubscriptionCharged)
	require.Zero(t, r.WalletCharged)
	require.Equal(t, 3309, r.Outstanding)
}

func TestSettleSubscriptionWalletRequestUsesAuthorizedWalletOnly(t *testing.T) {
	truncateTables(t)
	require.NoError(t, DB.Create(&User{Id: 9321, Username: "authorized-sub-user", Quota: 100}).Error)
	require.NoError(t, DB.Create(&UserSubscription{Id: 9321, UserId: 9321, AmountTotal: 11}).Error)
	r, err := SettleSubscriptionWalletRequest(SubscriptionWalletSettlementParams{UserID: 9321, RequestID: "due-authorized", SubscriptionID: 9321, Due: 3320, WalletAuthorized: true})
	require.NoError(t, err)
	require.Equal(t, int64(11), r.SubscriptionCharged)
	require.Equal(t, 100, r.WalletCharged)
	require.Equal(t, 3209, r.Outstanding)
	quota, err := GetUserQuota(9321, false)
	require.NoError(t, err)
	require.Equal(t, 0, quota)
}

func TestSettleSubscriptionWalletRequestDoesNotRedebitPrepaidSubscription(t *testing.T) {
	truncateTables(t)
	require.NoError(t, DB.Create(&User{Id: 9322, Username: "prepaid-sub-user", Quota: 0}).Error)
	require.NoError(t, DB.Create(&UserSubscription{Id: 9322, UserId: 9322, AmountTotal: 11, AmountUsed: 11}).Error)
	r, err := SettleSubscriptionWalletRequest(SubscriptionWalletSettlementParams{UserID: 9322, RequestID: "due-prepaid", SubscriptionID: 9322, Due: 3320, SubscriptionPrepaid: 11})
	require.NoError(t, err)
	require.Equal(t, int64(11), r.SubscriptionCharged)
	require.Equal(t, int64(11), r.SubscriptionPrepaid)
	require.Equal(t, 3309, r.Outstanding)
	var sub UserSubscription
	require.NoError(t, DB.First(&sub, 9322).Error)
	require.Equal(t, int64(11), sub.AmountUsed)
}

func TestSettleSubscriptionWalletRequestRollsBackAndRetries(t *testing.T) {
	truncateTables(t)
	require.NoError(t, DB.Create(&User{Id: 9323, Username: "sub-retry-user", Quota: 100}).Error)
	require.NoError(t, DB.Create(&UserSubscription{Id: 9323, UserId: 9323, AmountTotal: 11}).Error)
	walletSettlementBeforeCommit = func() error { return errors.New("injected failure") }
	t.Cleanup(func() { walletSettlementBeforeCommit = nil })
	_, err := SettleSubscriptionWalletRequest(SubscriptionWalletSettlementParams{UserID: 9323, RequestID: "due-retry", SubscriptionID: 9323, Due: 3320, WalletAuthorized: true})
	require.Error(t, err)
	var sub UserSubscription
	require.NoError(t, DB.First(&sub, 9323).Error)
	require.Zero(t, sub.AmountUsed)
	quota, err := GetUserQuota(9323, false)
	require.NoError(t, err)
	require.Equal(t, 100, quota)
	walletSettlementBeforeCommit = nil
	r, err := SettleSubscriptionWalletRequest(SubscriptionWalletSettlementParams{UserID: 9323, RequestID: "due-retry", SubscriptionID: 9323, Due: 3320, WalletAuthorized: true})
	require.NoError(t, err)
	require.Equal(t, 100, r.WalletCharged)
}

func TestSettleSubscriptionWalletRequestIsIdempotentAcrossSessions(t *testing.T) {
	truncateTables(t)
	require.NoError(t, DB.Create(&User{Id: 9324, Username: "concurrent-sub-user", Quota: 100}).Error)
	require.NoError(t, DB.Create(&UserSubscription{Id: 9324, UserId: 9324, AmountTotal: 11}).Error)
	var wg sync.WaitGroup
	errs := make(chan error, 5)
	for range 5 {
		wg.Go(func() {
			_, err := SettleSubscriptionWalletRequest(SubscriptionWalletSettlementParams{UserID: 9324, RequestID: "due-concurrent", SubscriptionID: 9324, Due: 3320, WalletAuthorized: true})
			errs <- err
		})
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		require.NoError(t, err)
	}
	var sub UserSubscription
	require.NoError(t, DB.First(&sub, 9324).Error)
	require.Equal(t, int64(11), sub.AmountUsed)
	quota, err := GetUserQuota(9324, false)
	require.NoError(t, err)
	require.Zero(t, quota)
}
