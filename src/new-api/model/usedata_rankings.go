package model

import (
	"errors"
	"fmt"
	"math"

	"github.com/QuantumNous/new-api/common"
	"gorm.io/gorm"
)

// ErrCacheTokenUsageOverflow means the closed-window aggregate cannot be
// represented faithfully. Callers must treat it as unavailable, never as a
// wrapped or partial public statistic.
var ErrCacheTokenUsageOverflow = errors.New("cache token usage aggregate overflow")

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
	accounts, err := GetCacheTokenUsageByAccount(startTime, endTime)
	if err != nil {
		return CacheTokenUsageTotal{}, err
	}
	if len(accounts) == 0 {
		return CacheTokenUsageTotal{}, nil
	}
	total := CacheTokenUsageTotal{Version: CacheTokenStatsVersionNormalizedInput}
	for _, account := range accounts {
		var ok bool
		if total.TokenUsed, ok = checkedCacheTokenAdd(total.TokenUsed, account.TokenUsed); !ok {
			return CacheTokenUsageTotal{}, ErrCacheTokenUsageOverflow
		}
		if total.CacheReadTokens, ok = checkedCacheTokenAdd(total.CacheReadTokens, account.CacheReadTokens); !ok {
			return CacheTokenUsageTotal{}, ErrCacheTokenUsageOverflow
		}
		if account.Version < total.Version {
			total.Version = account.Version
		}
	}
	total.Reliable = total.Version == CacheTokenStatsVersionNormalizedInput && total.TokenUsed >= total.CacheReadTokens
	return total, nil
}

// GetCacheTokenUsageByAccount merges the closed window by the real account
// identity. It includes zero/system user IDs and zero denominators so callers
// can reject any unknown row while counting only real positive accounts.
func GetCacheTokenUsageByAccount(startTime int64, endTime int64) ([]CacheTokenUsageByAccount, error) {
	// Do not ask the database to SUM these signed 64-bit columns. SQLite and
	// PostgreSQL reject an overflowing SUM while other engines can differ; raw
	// rows plus checked addition give every engine the same fail-closed result.
	type cacheTokenUsageRow struct {
		UserID          int   `gorm:"column:user_id"`
		TokenUsed       int64 `gorm:"column:token_used"`
		CacheReadTokens int64 `gorm:"column:cache_read_tokens"`
		Version         int   `gorm:"column:version"`
	}
	var source []cacheTokenUsageRow
	query := DB.Table("quota_data").
		Select("user_id, cache_token_denominator as token_used, cache_read_tokens, cache_token_stats_version as version")
	query = applyRankingQuotaTimeRange(query, startTime, endTime)
	err := query.Find(&source).Error
	if err != nil {
		return nil, err
	}
	byAccount := make(map[int]CacheTokenUsageByAccount, len(source))
	for _, row := range source {
		account, exists := byAccount[row.UserID]
		if !exists {
			account = CacheTokenUsageByAccount{UserID: row.UserID, Version: row.Version}
		}
		var ok bool
		if account.TokenUsed, ok = checkedCacheTokenAdd(account.TokenUsed, row.TokenUsed); !ok {
			return nil, ErrCacheTokenUsageOverflow
		}
		if account.CacheReadTokens, ok = checkedCacheTokenAdd(account.CacheReadTokens, row.CacheReadTokens); !ok {
			return nil, ErrCacheTokenUsageOverflow
		}
		if exists && row.Version < account.Version {
			account.Version = row.Version
		}
		byAccount[row.UserID] = account
	}
	rows := make([]CacheTokenUsageByAccount, 0, len(byAccount))
	for _, account := range byAccount {
		rows = append(rows, account)
	}
	for i := range rows {
		rows[i].Reliable = rows[i].Version == CacheTokenStatsVersionNormalizedInput && rows[i].TokenUsed >= rows[i].CacheReadTokens
	}
	return rows, nil
}

func checkedCacheTokenAdd(left, right int64) (int64, bool) {
	if right > 0 && left > math.MaxInt64-right {
		return 0, false
	}
	if right < 0 && left < math.MinInt64-right {
		return 0, false
	}
	return left + right, true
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
