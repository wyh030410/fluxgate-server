package service

import (
	"strings"
	"time"

	"github.com/QuantumNous/new-api/relaykit/dto"
)

// Standard synchronous messages pricing, USD per million tokens. Columns are
// ordinary input, output, cache read, five-minute write and one-hour write.
// Checked against the provider model pages on 2026-12-09. These reference
// rates are independent of gateway tariffs and are never used in settlement.
var standardClaudeRates = map[string][5]float64{
	"claude-haiku-5-5":  {0.10, 0.50, 0.01, 0.125, 0.20},
	"claude-opus-5-5":   {4, 20, 0.20, 5, 8},
	"claude-sonnet-5-5": {2, 10, 0.10, 2.5, 4},
	"claude-fable-5-2":  {8, 40, 0.20, 10, 16},
	"claude-fable-5-1":  {10, 50, 0.25, 12.5, 20},
	"claude-fable-5":    {10, 50, 1, 12.5, 20},
	"claude-opus-5":     {5, 25, 0.50, 6.25, 10},
}

// Standard Claude API rates from https://platform.claude.com/docs/en/about-claude/pricing.
// Match only exact upstream IDs (including the published 4.5 aliases).
var claude4ReferenceRates = map[string][5]float64{
	"claude-haiku-4-5":           {1, 5, 0.10, 1.25, 2},
	"claude-haiku-4-5-20251001":  {1, 5, 0.10, 1.25, 2},
	"claude-opus-4-5":            {5, 25, 0.50, 6.25, 10},
	"claude-opus-4-5-20251101":   {5, 25, 0.50, 6.25, 10},
	"claude-opus-4-6":            {5, 25, 0.50, 6.25, 10},
	"claude-opus-4-7":            {5, 25, 0.50, 6.25, 10},
	"claude-opus-4-8":            {5, 25, 0.50, 6.25, 10},
	"claude-sonnet-4-5":          {3, 15, 0.30, 3.75, 6},
	"claude-sonnet-4-5-20250929": {3, 15, 0.30, 3.75, 6},
}

// These models publish a single standard input/output tier and a cache-read
// rate. The source has no separately priced cache write for these models.
var standardOpenAIRates = map[string][5]float64{
	"gpt-4o":       {2.50, 10, 1.25},
	"gpt-4o-mini":  {0.15, 0.60, 0.075},
	"gpt-4.1":      {2, 8, 0.50},
	"gpt-4.1-mini": {0.40, 1.60, 0.10},
}

type referenceSnapshot struct {
	Model      string     `json:"model"`
	Source     string     `json:"source"`
	Version    string     `json:"rule_version"`
	RecordedAt int64      `json:"recorded_at"`
	Tier       string     `json:"tier"`
	Rates      [5]float64 `json:"usd_per_million_input_output_read_write5m_write1h"`
	Usage      [5]int     `json:"tokens_input_output_read_write5m_write1h"`
	Amount     float64    `json:"usd"`
}

// The published rates describe standard synchronous requests. Special speed,
// residency and service-tier prices require separate provider evidence.
func standardReferenceRequest(request dto.Request) bool {
	switch r := request.(type) {
	case *dto.ClaudeRequest:
		return len(r.Speed) == 0 && r.ServiceTier == "" && r.InferenceGeo == ""
	case *dto.GeneralOpenAIRequest:
		return len(r.ServiceTier) == 0
	case *dto.OpenAIResponsesRequest:
		return r.ServiceTier == ""
	default:
		return request == nil
	}
}

func referenceQuote(model string, s textQuotaSummary) *referenceSnapshot {
	rates, ok := standardClaudeRates[model]
	version := "2026-12-09.standard.v1"
	source := "https://platform.claude.com/docs/en/models/" + strings.TrimPrefix(model, "claude-") + "/overview"
	if current, exists := claude4ReferenceRates[model]; exists {
		rates, ok = current, true
		source = "https://platform.claude.com/docs/en/about-claude/pricing"
		version = "2026-12-21.standard.v1"
	}
	if !ok {
		rates, ok = standardOpenAIRates[model]
		source = "https://developers.openai.com/api/docs/models/" + model
		if s.IsClaudeUsageSemantic || cacheWriteTokensTotal(s) != 0 {
			return nil
		}
	}
	if !ok || s.TotalTokens == 0 && s.CacheTokens == 0 && cacheWriteTokensTotal(s) == 0 || s.ImageTokens != 0 || s.AudioTokens != 0 || len(s.ToolSurchargeItems) != 0 || s.CacheCreationTokens12h != 0 {
		return nil
	}
	writes := s.CacheCreationTokens5m + s.CacheCreationTokens1h
	if (s.CacheCreationTokens != 0 && s.CacheCreationTokens != writes) || writes != cacheWriteTokensTotal(s) {
		return nil // The duration of at least one write is unknown.
	}
	input := s.PromptTokens
	if !s.IsClaudeUsageSemantic {
		input -= s.CacheTokens + writes
	}
	usage := [5]int{input, s.CompletionTokens, s.CacheTokens, s.CacheCreationTokens5m, s.CacheCreationTokens1h}
	tier := "standard"
	if model == "claude-haiku-5-5" && input+s.CacheTokens+writes > 100000 {
		tier = "standard-over-100000-input"
		rates = [5]float64{0.50, 2.50, 0.05, 0.625, 1}
	}
	var amount float64
	for i, tokens := range usage {
		if tokens < 0 {
			return nil
		}
		amount += float64(tokens) * rates[i]
	}
	return &referenceSnapshot{
		Model:      model,
		Source:     source,
		Version:    version,
		RecordedAt: time.Now().Unix(), Tier: tier,
		Rates: rates, Usage: usage, Amount: amount / 1000000,
	}
}
