package dto

import (
	"encoding/json"
	"testing"

	"github.com/stretchr/testify/require"
)

func TestRealtimeDoneRetainsDeliveryAndResponseIdentity(t *testing.T) {
	var event RealtimeEvent
	require.NoError(t, json.Unmarshal([]byte(`{
		"type":"response.done",
		"event_id":"evt-delivery-1",
		"response":{"id":"resp-logical-1","usage":{"input_tokens":50,"output_tokens":20,"total_tokens":70}}
	}`), &event))
	require.Equal(t, "evt-delivery-1", event.EventId)
	require.NotNil(t, event.Response)
	require.Equal(t, "resp-logical-1", event.Response.Id)
	require.Equal(t, 70, event.Response.Usage.TotalTokens)
}

func TestRealtimeDoneWithoutResponseIdentityDoesNotInventOne(t *testing.T) {
	var event RealtimeEvent
	require.NoError(t, json.Unmarshal([]byte(`{
		"type":"response.done",
		"event_id":"evt-delivery-legacy",
		"response":{"usage":{"total_tokens":50}}
	}`), &event))
	require.NotNil(t, event.Response)
	require.Empty(t, event.Response.Id)
	require.Equal(t, "evt-delivery-legacy", event.EventId)
}
