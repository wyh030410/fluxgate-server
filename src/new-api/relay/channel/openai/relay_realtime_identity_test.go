package openai

import (
	"testing"

	"github.com/QuantumNous/new-api/relaykit/dto"
	"github.com/stretchr/testify/require"
)

func TestRealtimeSettlementEventKeyUsesProtocolIdentityNotUsage(t *testing.T) {
	first := &dto.RealtimeEvent{EventId: "delivery-1", Response: &dto.RealtimeResponse{Id: "response-1", Usage: &dto.RealtimeUsage{TotalTokens: 50}}}
	second := &dto.RealtimeEvent{EventId: "delivery-2", Response: &dto.RealtimeResponse{Id: "response-2", Usage: &dto.RealtimeUsage{TotalTokens: 50}}}
	replay := &dto.RealtimeEvent{EventId: "delivery-replay", Response: &dto.RealtimeResponse{Id: "response-1", Usage: &dto.RealtimeUsage{TotalTokens: 50}}}

	firstKey, ok := realtimeSettlementEventKey(first)
	require.True(t, ok)
	secondKey, ok := realtimeSettlementEventKey(second)
	require.True(t, ok)
	replayKey, ok := realtimeSettlementEventKey(replay)
	require.True(t, ok)
	require.NotEqual(t, firstKey, secondKey, "equal usage does not mean duplicate")
	require.Equal(t, firstKey, replayKey, "the response id is stable across delivery retries")
}

func TestRealtimeSettlementEventKeyFallsBackOnlyToDeliveryID(t *testing.T) {
	key, ok := realtimeSettlementEventKey(&dto.RealtimeEvent{EventId: "legacy-delivery", Response: &dto.RealtimeResponse{Usage: &dto.RealtimeUsage{TotalTokens: 50}}})
	require.True(t, ok)
	require.Equal(t, "event:legacy-delivery", key)
	_, ok = realtimeSettlementEventKey(&dto.RealtimeEvent{Response: &dto.RealtimeResponse{Usage: &dto.RealtimeUsage{TotalTokens: 50}}})
	require.False(t, ok)
}
