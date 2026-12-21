package model

import (
	"fmt"

	"github.com/QuantumNous/new-api/common"
	"gorm.io/gorm"
)

type RankingQuotaTotal struct {
	ModelName   string `json:"model_name"`
	TotalTokens int64  `json:"total_tokens"`
}

type RankingQuotaBucket struct {
	ModelName string `json:"model_name"`
	Bucket    int64  `json:"bucket"`
	Tokens    int64  `json:"tokens"`
}

func GetRankingQuotaTotals(startTime int64, endTime int64) ([]RankingQuotaTotal, error) {
	var rows []RankingQuotaTotal
	query := DB.Table("quota_data").
		Select("model_name, sum(token_used) as total_tokens").
		Where("model_name <> ''").
		Group("model_name").
		Having("sum(token_used) > 0").
		Order("total_tokens DESC")
	query = applyRankingQuotaTimeRange(query, startTime, endTime)
	err := query.Find(&rows).Error
	return rows, err
}

type ModelUsageTotal struct {
	ModelName string `json:"model_name"`
	Requests  int64  `json:"requests"`
	Tokens    int64  `json:"tokens"`
}

// CacheTokenUsageTotal is an aggregate only: it deliberately contains no
// user, token, channel, or request-level data. TokenUsed is the complete
// prompt-plus-completion total retained by quota_data, so callers must not
// present CacheReadTokens / TokenUsed as an input-only cache-hit rate.
type CacheTokenUsageTotal struct {
	TokenUsed       int64 `json:"token_used"`
	CacheReadTokens int64 `json:"cache_read_tokens"`
	Version         int   `json:"version"`
	Reliable        bool  `json:"-"`
}

// CacheTokenUsageByAccount is deliberately keyed by UserID rather than
// username, token, channel, or a quota-data row. UserID is the persisted
// account identity and remains correct if a username changes or an account
// uses many keys/channels.
type CacheTokenUsageByAccount struct {
	UserID          int   `json:"user_id"`
	TokenUsed       int64 `json:"token_used"`
	CacheReadTokens int64 `json:"cache_read_tokens"`
	Version         int   `json:"version"`
	Reliable        bool  `json:"-"`
}

// GetCacheTokenUsageTotal returns the token-weighted cache-read numerator and
// its complete-token denominator for a closed time range.
func GetCacheTokenUsageTotal(startTime int64, endTime int64) (CacheTokenUsageTotal, error) {
	var total CacheTokenUsageTotal
	query := DB.Table("quota_data").
		Select("COALESCE(sum(cache_token_denominator), 0) as token_used, COALESCE(sum(cache_read_tokens), 0) as cache_read_tokens, COALESCE(min(cache_token_stats_version), 0) as version")
	query = applyRankingQuotaTimeRange(query, startTime, endTime)
	err := query.Scan(&total).Error
	total.Reliable = total.Version == CacheTokenStatsVersionNormalizedInput && total.TokenUsed >= total.CacheReadTokens
	return total, err
}

// GetCacheTokenUsageByAccount merges the closed window by the real account
// identity. It includes zero/system user IDs and zero denominators so callers
// can reject any unknown row while counting only real positive accounts.
func GetCacheTokenUsageByAccount(startTime int64, endTime int64) ([]CacheTokenUsageByAccount, error) {
	var rows []CacheTokenUsageByAccount
	query := DB.Table("quota_data").
		Select("user_id, COALESCE(sum(cache_token_denominator), 0) as token_used, COALESCE(sum(cache_read_tokens), 0) as cache_read_tokens, COALESCE(min(cache_token_stats_version), 0) as version").
		Group("user_id")
	query = applyRankingQuotaTimeRange(query, startTime, endTime)
	err := query.Find(&rows).Error
	for i := range rows {
		rows[i].Reliable = rows[i].Version == CacheTokenStatsVersionNormalizedInput && rows[i].TokenUsed >= rows[i].CacheReadTokens
	}
	return rows, err
}

// GetModelUsageTotals sums requests and tokens per model, including models
// that used no tokens.
func GetModelUsageTotals(startTime int64, endTime int64) ([]ModelUsageTotal, error) {
	var rows []ModelUsageTotal
	query := DB.Table("quota_data").
		Select("model_name, sum(count) as requests, sum(token_used) as tokens").
		Where("model_name <> ''").
		Group("model_name")
	query = applyRankingQuotaTimeRange(query, startTime, endTime)
	err := query.Find(&rows).Error
	return rows, err
}

func GetRankingQuotaBuckets(startTime int64, endTime int64, bucketSize int64) ([]RankingQuotaBucket, error) {
	if bucketSize <= 0 {
		bucketSize = 3600
	}
	bucketExpr := rankingBucketExpr(bucketSize)
	var rows []RankingQuotaBucket
	query := DB.Table("quota_data").
		Select(fmt.Sprintf("model_name, %s as bucket, sum(token_used) as tokens", bucketExpr)).
		Where("model_name <> ''").
		Group(fmt.Sprintf("model_name, %s", bucketExpr)).
		Having("sum(token_used) > 0").
		Order("bucket ASC")
	query = applyRankingQuotaTimeRange(query, startTime, endTime)
	err := query.Find(&rows).Error
	return rows, err
}

func rankingBucketExpr(bucketSize int64) string {
	if common.UsingMainDatabase(common.DatabaseTypeMySQL) {
		return fmt.Sprintf("FLOOR(created_at / %d) * %d", bucketSize, bucketSize)
	}
	return fmt.Sprintf("(created_at / %d) * %d", bucketSize, bucketSize)
}

func applyRankingQuotaTimeRange(query *gorm.DB, startTime int64, endTime int64) *gorm.DB {
	if startTime > 0 {
		query = query.Where("created_at >= ?", startTime)
	}
	if endTime > 0 {
		query = query.Where("created_at <= ?", endTime)
	}
	return query
}
