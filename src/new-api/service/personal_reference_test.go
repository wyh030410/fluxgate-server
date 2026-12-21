package service

import (
	"testing"

	"github.com/stretchr/testify/require"
)

func TestClaudeModelReferenceRates(t *testing.T) {
	s := textQuotaSummary{IsClaudeUsageSemantic: true, PromptTokens: 100, CompletionTokens: 10, TotalTokens: 110, CacheTokens: 20, CacheCreationTokens: 40, CacheCreationTokens5m: 32, CacheCreationTokens1h: 8}
	for _, tc := range []struct {
		models   []string
		rates    [5]float64
		microUSD float64
	}{
		{[]string{"claude-haiku-4-5", "claude-haiku-4-5-20251001"}, [5]float64{1, 5, .1, 1.25, 2}, 208},
		{[]string{"claude-opus-4-5", "claude-opus-4-5-20251101", "claude-opus-4-6", "claude-opus-4-7", "claude-opus-4-8"}, [5]float64{5, 25, .5, 6.25, 10}, 1040},
		{[]string{"claude-sonnet-4-5", "claude-sonnet-4-5-20250929"}, [5]float64{3, 15, .3, 3.75, 6}, 624},
		{[]string{"claude-opus-5-5"}, [5]float64{4, 20, .2, 5, 8}, 828},
	} {
		for _, model := range tc.models {
			t.Run(model, func(t *testing.T) {
				q := referenceQuote(model, s)
				require.NotNil(t, q)
				require.Equal(t, tc.rates, q.Rates)
				require.Equal(t, [5]int{100, 10, 20, 32, 8}, q.Usage)
				require.Equal(t, tc.microUSD/1e6, q.Amount)
			})
		}
	}
	for _, model := range []string{"haiku-4-5", "claude-haiku-4-5-20251002", "vendor/claude-opus-4-8", "claude-opus-4-8-fast"} {
		require.Nil(t, referenceQuote(model, s))
	}
	s.CacheCreationTokens++
	require.Nil(t, referenceQuote("claude-haiku-4-5-20251001", s))
}

func TestPersonalReference(t *testing.T) {
	s := textQuotaSummary{IsClaudeUsageSemantic: true, PromptTokens: 99700, CompletionTokens: 35, CacheTokens: 100, CacheCreationTokens: 200, CacheCreationTokens5m: 50, CacheCreationTokens1h: 150, TotalTokens: 99735, GroupRatio: 0.2}
	short := referenceQuote("claude-haiku-5-5", s)
	require.NotNil(t, short)
	require.InDelta(t, (99700*.10+35*.50+100*.01+50*.125+150*.20)/1e6, short.Amount, 1e-12)
	s.PromptTokens++
	long := referenceQuote("claude-haiku-5-5", s)
	require.NotNil(t, long)
	require.InDelta(t, (99701*.50+35*2.5+100*.05+50*.625+150)/1e6, long.Amount, 1e-12)
	s.IsClaudeUsageSemantic = false
	s.PromptTokens += 300
	require.Equal(t, long.Amount, referenceQuote("claude-haiku-5-5", s).Amount)
	s.CacheCreationTokens++
	require.Nil(t, referenceQuote("claude-haiku-5-5", s))
	require.Nil(t, referenceQuote("unverified-alias", s))
}

func TestPersonalReferenceOpenAI(t *testing.T) {
	s := textQuotaSummary{PromptTokens: 1000, CacheTokens: 250, CompletionTokens: 50, TotalTokens: 1050}
	quote := referenceQuote("gpt-4o", s)
	require.NotNil(t, quote)
	require.Contains(t, quote.Source, "openai.com")
	require.Equal(t, (750*2.5+250*1.25+50*10)/1e6, quote.Amount)
	s.CacheCreationTokens = 10
	require.Nil(t, referenceQuote("gpt-4o", s))
}
