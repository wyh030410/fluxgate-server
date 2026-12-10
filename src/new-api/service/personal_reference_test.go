package service

import (
	"testing"

	"github.com/stretchr/testify/require"
)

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
