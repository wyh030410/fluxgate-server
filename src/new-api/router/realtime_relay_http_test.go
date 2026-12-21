package router

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
	"github.com/stretchr/testify/require"
)

// TestRealtimeRelayNormalTokenAuth505070 deliberately uses GET /v1/realtime,
// rather than the Responses WebSocket endpoint.  It proves the normal router
// authentication and channel-selection path reaches the OpenAI realtime relay.
func TestRealtimeRelayNormalTokenAuth505070(t *testing.T) {
	harness := newRelayHarness(t)
	upgrader := websocket.Upgrader{}
	upstreamDone := make(chan struct{})
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer close(upstreamDone)
		require.Equal(t, http.MethodGet, r.Method)
		require.Equal(t, "Bearer sk-realtime", r.Header.Get("Authorization"))
		conn, err := upgrader.Upgrade(w, r, nil)
		require.NoError(t, err)
		defer conn.Close()
		for index, tokens := range []int{50, 50, 70} {
			require.NoError(t, conn.WriteJSON(map[string]any{
				"type": "response.done", "event_id": "delivery-" + string(rune('a'+index)),
				"response": map[string]any{"id": "realtime-response-" + string(rune('a'+index)), "usage": map[string]any{"input_tokens": tokens, "output_tokens": 0, "total_tokens": tokens}},
			}))
		}
		time.Sleep(30 * time.Millisecond)
	}))
	defer upstream.Close()

	channel := harness.newChannel(1, "sk-realtime")
	channel.BaseURL = &upstream.URL
	harness.install(t, channel)

	wsURL := "ws" + strings.TrimPrefix(harness.gateway.URL, "http") + "/v1/realtime?model=" + relayTestModel
	headers := http.Header{"Authorization": []string{"Bearer " + harness.tokenKey}}
	client, _, err := websocket.DefaultDialer.Dial(wsURL, headers)
	require.NoError(t, err)
	defer client.Close()
	for range 3 {
		_, _, err = client.ReadMessage()
		require.NoError(t, err)
	}
	select {
	case <-upstreamDone:
	case <-time.After(3 * time.Second):
		t.Fatal("realtime upstream did not finish")
	}
}
