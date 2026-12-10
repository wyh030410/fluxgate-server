package openai

import (
	"strings"
	"testing"

	"github.com/QuantumNous/new-api/constant"
	"github.com/stretchr/testify/require"
)

func TestPlaygroundStreamTerminal(t *testing.T) {
	original := constant.StreamingTimeout
	constant.StreamingTimeout = 30
	t.Cleanup(func() { constant.StreamingTimeout = original })
	for _, tc := range []struct {
		name, terminal string
		complete       bool
	}{
		{"truncated", "", false},
		{"done", "data: [DONE]\n\n", true},
		{"finish then eof", "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n", true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			chunk := "data: {\"choices\":[{\"delta\":{\"content\":\"piece\"}}]}\n\n"
			c, out, resp, info := newResponsesChatTestContext(t, strings.Repeat(chunk, 4)+tc.terminal, true)
			info.IsPlayground = true
			_, err := OaiStreamHandler(c, info, resp)
			require.Nil(t, err)
			require.Equal(t, 4, strings.Count(out.Body.String(), "\"piece\""))
			require.Equal(t, tc.complete, strings.Contains(out.Body.String(), "data: [DONE]"))
		})
	}
}
