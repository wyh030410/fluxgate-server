package service

import (
	"cmp"
	"math/big"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/QuantumNous/new-api/common"
	"github.com/QuantumNous/new-api/model"
	"github.com/QuantumNous/new-api/setting/operation_setting"
)

// ModelSquareOrder lists model names for the model square sorts. Models
// missing from a list follow it by name. It holds no usage figures, because
// the model square can be public while the rankings page is off.
type ModelSquareOrder struct {
	Recommended []string `json:"recommended"`
	Requests    []string `json:"requests"`
	Tokens      []string `json:"tokens"`
}

// PublicCacheTokenStats is safe to attach to the public pricing response: it
// exposes an aggregate only, never user, key, channel, or request detail.
// The denominator is all recorded prompt-plus-completion tokens, because that
// is the stable aggregate retained in quota_data across every supported DB.
type PublicCacheTokenStats struct {
	Available          bool     `json:"available"`
	AsOf               int64    `json:"as_of"`
	CacheReadTokenRate *float64 `json:"cache_read_token_rate"`
}

const publicCacheTokenWindow = 7 * 24 * time.Hour

const publicCacheTokenStatsTTL = 5 * time.Minute

var publicCacheTokenStatsCache struct {
	sync.Mutex
	stats                  PublicCacheTokenStats
	expiresAt              time.Time
	minAccounts            int
	maxContributionPercent int
	// queryFailed is intentionally internal. Both a failed query and a valid
	// but insufficient aggregate are exposed as the same anonymous
	// unavailable response.
	queryFailed bool
}

// recordPublicCacheTokenStatsRefreshFailure is deliberately fixed-category
// only: public aggregate refresh failures must not leak database errors,
// accounts, or request data into observability.
var recordPublicCacheTokenStatsRefreshFailure = func(reason string) {
	common.SysError(common.LogText("public_cache_token_stats_refresh_failed reason=%s", reason))
}

func publicCacheTokenStatsFailureReason(err error) string {
	if err != nil && strings.Contains(strings.ToLower(err.Error()), "overflow") {
		return "aggregation_overflow"
	}
	return "query_failed"
}

// GetPublicCacheTokenStats reports a rolling seven-day aggregate when the
// optional quota-data export is enabled. A disabled export is unavailable,
// rather than a misleading all-zero rate.
func GetPublicCacheTokenStats(now time.Time) (PublicCacheTokenStats, error) {
	asOf := now.UTC().Truncate(time.Hour)
	stats := PublicCacheTokenStats{
		Available: common.DataExportEnabled,
		AsOf:      asOf.Unix(),
	}
	if !stats.Available {
		return stats, nil
	}
	publicCacheTokenStatsCache.Lock()
	defer publicCacheTokenStatsCache.Unlock()
	setting := operation_setting.GetPublicCacheTokenStatsSetting()
	if now.Before(publicCacheTokenStatsCache.expiresAt) &&
		publicCacheTokenStatsCache.minAccounts == setting.MinAccounts &&
		publicCacheTokenStatsCache.maxContributionPercent == setting.MaxAccountContributionPercent {
		return publicCacheTokenStatsCache.stats, nil
	}
	// A terminal task whose durable evidence has not yet been delivered is
	// indistinguishable from an unknown contribution. State transitions
	// invalidate this cache, so a cold refresh can safely make one pending
	// query without adding a query to every anonymous hot hit.
	pending, err := model.GetPendingTerminalUsageTasks(1)
	if err != nil {
		recordPublicCacheTokenStatsRefreshFailure(publicCacheTokenStatsFailureReason(err))
		stats.Available = false
		cachePublicCacheTokenStats(stats, now, setting, true)
		return stats, nil
	}
	if len(pending) != 0 {
		stats.Available = false
		cachePublicCacheTokenStats(stats, now, setting, false)
		return stats, nil
	}
	start, end := asOf.Add(-publicCacheTokenWindow).Unix(), asOf.Unix()-1
	accounts, err := model.GetCacheTokenUsageByAccount(start, end)
	if err != nil {
		recordPublicCacheTokenStatsRefreshFailure(publicCacheTokenStatsFailureReason(err))
		// Query and checked-aggregate errors must fail closed just like a
		// database outage; never expose the optimistic export-enabled value.
		stats.Available = false
		cachePublicCacheTokenStats(stats, now, setting, true)
		return stats, nil
	}
	total, err := model.GetCacheTokenUsageTotal(start, end)
	if err != nil {
		recordPublicCacheTokenStatsRefreshFailure(publicCacheTokenStatsFailureReason(err))
		stats.Available = false
		cachePublicCacheTokenStats(stats, now, setting, true)
		return stats, nil
	}
	positiveAccounts := make([]model.CacheTokenUsageByAccount, 0, len(accounts))
	invalidAccount := false
	for _, account := range accounts {
		if account.UserID > 0 && account.TokenUsed > 0 {
			positiveAccounts = append(positiveAccounts, account)
		} else if account.UserID <= 0 && account.TokenUsed > 0 {
			invalidAccount = true
		}
	}
	if invalidAccount || !total.Reliable || total.TokenUsed <= 0 || len(positiveAccounts) < setting.MinAccounts || !accountsMeetPublicCacheTokenStatsPolicy(positiveAccounts, total.TokenUsed, setting.MaxAccountContributionPercent) {
		stats.Available = false
		cachePublicCacheTokenStats(stats, now, setting, false)
		return stats, nil
	}
	rate := float64(total.CacheReadTokens) / float64(total.TokenUsed)
	stats.CacheReadTokenRate = &rate
	cachePublicCacheTokenStats(stats, now, setting, false)
	return stats, nil
}

func cachePublicCacheTokenStats(stats PublicCacheTokenStats, now time.Time, setting *operation_setting.PublicCacheTokenStatsSetting, queryFailed bool) {
	publicCacheTokenStatsCache.stats = stats
	publicCacheTokenStatsCache.expiresAt = now.Add(publicCacheTokenStatsTTL)
	publicCacheTokenStatsCache.minAccounts = setting.MinAccounts
	publicCacheTokenStatsCache.maxContributionPercent = setting.MaxAccountContributionPercent
	publicCacheTokenStatsCache.queryFailed = queryFailed
}

func accountsMeetPublicCacheTokenStatsPolicy(accounts []model.CacheTokenUsageByAccount, total int64, maxPercent int) bool {
	if total <= 0 || maxPercent < 0 || maxPercent > 100 {
		return false
	}
	for _, account := range accounts {
		if !account.Reliable || account.TokenUsed <= 0 {
			return false
		}
		// Exact integer comparison: a contribution exactly at the limit passes.
		left := new(big.Int).Mul(big.NewInt(account.TokenUsed), big.NewInt(100))
		right := new(big.Int).Mul(big.NewInt(total), big.NewInt(int64(maxPercent)))
		if left.Cmp(right) > 0 {
			return false
		}
	}
	return true
}

// InvalidatePublicCacheTokenStatsCache is called after configuration changes,
// so a lower privacy threshold or a stricter one takes effect immediately.
func InvalidatePublicCacheTokenStatsCache() {
	publicCacheTokenStatsCache.Lock()
	publicCacheTokenStatsCache.stats = PublicCacheTokenStats{}
	publicCacheTokenStatsCache.expiresAt = time.Time{}
	publicCacheTokenStatsCache.queryFailed = false
	publicCacheTokenStatsCache.Unlock()
}

type modelUsageCacheItem struct {
	expiresAt time.Time
	totals    []model.ModelUsageTotal
}

var (
	modelUsageCacheMu sync.Mutex
	modelUsageCache   = map[int]modelUsageCacheItem{}
)

// GetModelUsageTotals returns each model's usage over the last days, cached
// like the rankings. Without dashboard data there is no usage.
func GetModelUsageTotals(days int) ([]model.ModelUsageTotal, error) {
	if !common.DataExportEnabled {
		return nil, nil
	}
	now := time.Now()
	modelUsageCacheMu.Lock()
	item, ok := modelUsageCache[days]
	modelUsageCacheMu.Unlock()
	if ok && now.Before(item.expiresAt) {
		return item.totals, nil
	}

	totals, err := model.GetModelUsageTotals(now.AddDate(0, 0, -days).Unix(), now.Unix())
	if err != nil {
		return nil, err
	}
	modelUsageCacheMu.Lock()
	modelUsageCache[days] = modelUsageCacheItem{expiresAt: now.Add(rankingCacheTTL), totals: totals}
	modelUsageCacheMu.Unlock()
	return totals, nil
}

// BuildModelSquareOrder orders the listed models for the model square sorts.
// Names that are not listed are left out.
func BuildModelSquareOrder(pricing []model.Pricing) ModelSquareOrder {
	listed := make(map[string]struct{}, len(pricing))
	for _, item := range pricing {
		listed[item.ModelName] = struct{}{}
	}
	setting := operation_setting.GetModelSquareSetting()
	totals, err := GetModelUsageTotals(setting.SortDays)
	if err != nil {
		common.SysError(common.LogText("failed to load model usage for the model square: %s", err.Error()))
	}
	order := ModelSquareOrder{
		Requests: modelNamesByUsage(totals, operation_setting.ModelSquareMetricRequests, listed),
		Tokens:   modelNamesByUsage(totals, operation_setting.ModelSquareMetricTokens, listed),
	}
	byMetric := order.Tokens
	if setting.SortMetric == operation_setting.ModelSquareMetricRequests {
		byMetric = order.Requests
	}
	if setting.SortMode == operation_setting.ModelSquareSortUsage {
		order.Recommended = byMetric
		return order
	}

	order.Recommended = make([]string, 0, len(setting.SortModels))
	for _, name := range setting.SortModels {
		if _, ok := listed[name]; ok && !slices.Contains(order.Recommended, name) {
			order.Recommended = append(order.Recommended, name)
		}
	}
	if setting.SortMode == operation_setting.ModelSquareSortMixed {
		pinned := len(order.Recommended)
		for _, name := range byMetric {
			if !slices.Contains(order.Recommended[:pinned], name) {
				order.Recommended = append(order.Recommended, name)
			}
		}
	}
	return order
}

// modelNamesByUsage lists the listed models that have usage of the metric,
// most used first and equal usage in byte order, as the web console does.
func modelNamesByUsage(totals []model.ModelUsageTotal, metric string, listed map[string]struct{}) []string {
	usage := make(map[string]int64, len(totals))
	names := make([]string, 0, len(totals))
	for _, total := range totals {
		value := total.Tokens
		if metric == operation_setting.ModelSquareMetricRequests {
			value = total.Requests
		}
		if _, ok := listed[total.ModelName]; ok && value > 0 {
			usage[total.ModelName] = value
			names = append(names, total.ModelName)
		}
	}
	slices.SortFunc(names, func(a, b string) int {
		return cmp.Or(cmp.Compare(usage[b], usage[a]), strings.Compare(a, b))
	})
	return names
}
