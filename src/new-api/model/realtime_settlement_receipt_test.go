package model

import (
	"sync"
	"testing"

	"github.com/stretchr/testify/require"
)

func TestRealtimeSettlementReceiptPersistsAcrossConnectionRetries(t *testing.T) {
	truncateTables(t)
	require.NoError(t, DB.AutoMigrate(&RealtimeSettlementReceipt{}))

	// Three independent response identities must all be admitted even when two
	// have the same usage. A replay from another websocket/process gets the
	// same protocol key and is rejected.
	for _, key := range []string{"response:r-50-a", "response:r-50-b", "response:r-70"} {
		claimed, err := ClaimRealtimeSettlement(771, key)
		require.NoError(t, err)
		require.True(t, claimed)
	}
	replay, err := ClaimRealtimeSettlement(771, "response:r-50-a")
	require.NoError(t, err)
	require.False(t, replay)
	var count int64
	require.NoError(t, DB.Model(&RealtimeSettlementReceipt{}).Where("user_id = ?", 771).Count(&count).Error)
	require.Equal(t, int64(3), count)
}

func TestRealtimeSettlementReceiptConcurrentClaimAndFailureRelease(t *testing.T) {
	truncateTables(t)
	require.NoError(t, DB.AutoMigrate(&RealtimeSettlementReceipt{}))
	var wait sync.WaitGroup
	claims := make(chan bool, 8)
	for range 8 {
		wait.Add(1)
		go func() {
			defer wait.Done()
			claimed, err := ClaimRealtimeSettlement(772, "response:shared")
			require.NoError(t, err)
			claims <- claimed
		}()
	}
	wait.Wait()
	close(claims)
	accepted := 0
	for claimed := range claims {
		if claimed {
			accepted++
		}
	}
	require.Equal(t, 1, accepted)
	require.NoError(t, ReleaseRealtimeSettlement(772, "response:shared"))
	retry, err := ClaimRealtimeSettlement(772, "response:shared")
	require.NoError(t, err)
	require.True(t, retry)
}
