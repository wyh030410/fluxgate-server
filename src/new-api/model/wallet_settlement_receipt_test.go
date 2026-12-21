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
