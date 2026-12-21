package service

import (
	"math"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/QuantumNous/new-api/common"
	"github.com/QuantumNous/new-api/model"
	"github.com/QuantumNous/new-api/setting/operation_setting"
	"github.com/glebarez/sqlite"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"gorm.io/gorm"
)

func TestGetPublicCacheTokenStatsFailsClosedOnCrossAccountOverflow(t *testing.T) {
	database, err := gorm.Open(sqlite.Open(":memory:"), &gorm.Config{})
	require.NoError(t, err)
	require.NoError(t, database.AutoMigrate(&model.QuotaData{}, &model.Task{}))
	previousDB, previousExport := model.DB, common.DataExportEnabled
	previousSetting := *operation_setting.GetPublicCacheTokenStatsSetting()
	model.DB, common.DataExportEnabled = database, true
	InvalidatePublicCacheTokenStatsCache()
	t.Cleanup(func() {
		model.DB, common.DataExportEnabled = previousDB, previousExport
		*operation_setting.GetPublicCacheTokenStatsSetting() = previousSetting
		InvalidatePublicCacheTokenStatsCache()
	})
	*operation_setting.GetPublicCacheTokenStatsSetting() = operation_setting.PublicCacheTokenStatsSetting{MinAccounts: 1, MaxAccountContributionPercent: 100}
	var reasons []string
	previousRecord := recordPublicCacheTokenStatsRefreshFailure
	recordPublicCacheTokenStatsRefreshFailure = func(reason string) { reasons = append(reasons, reason) }
	t.Cleanup(func() { recordPublicCacheTokenStatsRefreshFailure = previousRecord })
	now := time.Now().UTC().Truncate(time.Hour)
	require.NoError(t, database.Create([]model.QuotaData{
		{UserID: 1, CreatedAt: now.Add(-time.Hour).Unix(), CacheTokenDenominator: math.MaxInt64, CacheTokenStatsVersion: model.CacheTokenStatsVersionNormalizedInput},
		{UserID: 2, CreatedAt: now.Add(-time.Hour).Unix(), CacheTokenDenominator: 1, CacheTokenStatsVersion: model.CacheTokenStatsVersionNormalizedInput},
	}).Error)
	stats, err := GetPublicCacheTokenStats(now)
	require.NoError(t, err)
	assert.False(t, stats.Available)
	assert.True(t, publicCacheTokenStatsCache.queryFailed)
	assert.Equal(t, []string{"aggregation_overflow"}, reasons)
}

func TestGetPublicCacheTokenStatsCachesDatabaseFailureAsUnavailable(t *testing.T) {
	database, err := gorm.Open(sqlite.Open(":memory:"), &gorm.Config{})
	require.NoError(t, err)
	require.NoError(t, database.AutoMigrate(&model.QuotaData{}, &model.Task{}))
	previousDB, previousExport := model.DB, common.DataExportEnabled
	previousSetting := *operation_setting.GetPublicCacheTokenStatsSetting()
	model.DB, common.DataExportEnabled = database, true
	InvalidatePublicCacheTokenStatsCache()
	t.Cleanup(func() {
		model.DB, common.DataExportEnabled = previousDB, previousExport
		*operation_setting.GetPublicCacheTokenStatsSetting() = previousSetting
		InvalidatePublicCacheTokenStatsCache()
	})
	*operation_setting.GetPublicCacheTokenStatsSetting() = operation_setting.PublicCacheTokenStatsSetting{MinAccounts: 1, MaxAccountContributionPercent: 100}
	var reasons []string
	previousRecord := recordPublicCacheTokenStatsRefreshFailure
	recordPublicCacheTokenStatsRefreshFailure = func(reason string) { reasons = append(reasons, reason) }
	t.Cleanup(func() { recordPublicCacheTokenStatsRefreshFailure = previousRecord })
	require.NoError(t, database.Exec("DROP TABLE quota_data").Error)
	queries := 0
	require.NoError(t, database.Callback().Query().Before("gorm:query").Register("count-cache-stat-failure", func(*gorm.DB) { queries++ }))
	now := time.Now().UTC().Truncate(time.Hour)
	stats, err := GetPublicCacheTokenStats(now)
	require.NoError(t, err)
	assert.False(t, stats.Available)
	require.Greater(t, queries, 0)
	firstQueries := queries
	stats, err = GetPublicCacheTokenStats(now.Add(time.Second))
	require.NoError(t, err)
	assert.False(t, stats.Available)
	assert.Equal(t, firstQueries, queries, "the failure must be merged by the short TTL")
	assert.True(t, publicCacheTokenStatsCache.queryFailed)
	assert.Equal(t, []string{"query_failed"}, reasons)
}

func TestBuildModelSquareOrder(t *testing.T) {
	database, err := gorm.Open(sqlite.Open(":memory:"), &gorm.Config{})
	require.NoError(t, err)
	sqlDB, err := database.DB()
	require.NoError(t, err)
	sqlDB.SetMaxOpenConns(1)
	require.NoError(t, database.AutoMigrate(&model.QuotaData{}, &model.Task{}))
	previousDB := model.DB
	previousOrder := *operation_setting.GetModelSquareSetting()
	previousDataExport := common.DataExportEnabled
	model.DB = database
	t.Cleanup(func() {
		model.DB = previousDB
		*operation_setting.GetModelSquareSetting() = previousOrder
		common.DataExportEnabled = previousDataExport
		modelUsageCache = map[int]modelUsageCacheItem{}
		_ = sqlDB.Close()
	})

	hourAgo := time.Now().Add(-time.Hour).Unix()
	require.NoError(t, database.Create(&[]model.QuotaData{
		{ModelName: "gamma", CreatedAt: hourAgo, Count: 5, TokenUsed: 900},
		// Ties with gamma: byte order puts upper case first.
		{ModelName: "Kappa", CreatedAt: hourAgo, Count: 5, TokenUsed: 900},
		{ModelName: "beta", CreatedAt: hourAgo, Count: 9, TokenUsed: 100},
		{ModelName: "beta", CreatedAt: hourAgo - 3600, Count: 1, TokenUsed: 50},
		// Per-call models can have requests without tokens.
		{ModelName: "delta", CreatedAt: hourAgo, Count: 3},
		{ModelName: "alpha", CreatedAt: hourAgo - 10*24*3600, Count: 99, TokenUsed: 9999},
		{ModelName: "retired", CreatedAt: hourAgo, Count: 50, TokenUsed: 5000},
	}).Error)
	pricing := []model.Pricing{{ModelName: "alpha"}, {ModelName: "beta"}, {ModelName: "delta"}, {ModelName: "gamma"}, {ModelName: "Kappa"}, {ModelName: "zeta"}}
	requests := []string{"beta", "Kappa", "gamma", "delta"}
	tokens := []string{"Kappa", "gamma", "beta"}

	for _, tc := range []struct {
		name       string
		setting    operation_setting.ModelSquareSetting
		dataExport bool
		want       ModelSquareOrder
	}{
		{
			name:       "no config keeps name order",
			setting:    operation_setting.ModelSquareSetting{SortMode: "manual", SortMetric: "tokens", SortDays: 7, SortModels: []string{}},
			dataExport: true,
			want:       ModelSquareOrder{Recommended: []string{}, Requests: requests, Tokens: tokens},
		},
		{
			name:       "manual drops unlisted and repeated names",
			setting:    operation_setting.ModelSquareSetting{SortMode: "manual", SortMetric: "tokens", SortDays: 7, SortModels: []string{"zeta", "retired", "alpha", "zeta"}},
			dataExport: true,
			want:       ModelSquareOrder{Recommended: []string{"zeta", "alpha"}, Requests: requests, Tokens: tokens},
		},
		{
			name:       "most requests",
			setting:    operation_setting.ModelSquareSetting{SortMode: "usage", SortMetric: "requests", SortDays: 7},
			dataExport: true,
			want:       ModelSquareOrder{Recommended: requests, Requests: requests, Tokens: tokens},
		},
		{
			name:       "most tokens leaves models without tokens to the name tail",
			setting:    operation_setting.ModelSquareSetting{SortMode: "usage", SortMetric: "tokens", SortDays: 7},
			dataExport: true,
			want:       ModelSquareOrder{Recommended: tokens, Requests: requests, Tokens: tokens},
		},
		{
			name:       "pinned models come before the most used",
			setting:    operation_setting.ModelSquareSetting{SortMode: "mixed", SortMetric: "tokens", SortDays: 7, SortModels: []string{"delta", "retired", "beta"}},
			dataExport: true,
			want:       ModelSquareOrder{Recommended: []string{"delta", "beta", "Kappa", "gamma"}, Requests: requests, Tokens: tokens},
		},
		{
			name:       "longer period counts older usage",
			setting:    operation_setting.ModelSquareSetting{SortMode: "usage", SortMetric: "tokens", SortDays: 30},
			dataExport: true,
			want:       ModelSquareOrder{Recommended: []string{"alpha", "Kappa", "gamma", "beta"}, Requests: []string{"alpha", "beta", "Kappa", "gamma", "delta"}, Tokens: []string{"alpha", "Kappa", "gamma", "beta"}},
		},
		{
			name:    "without dashboard data usage sorts fall back to names",
			setting: operation_setting.ModelSquareSetting{SortMode: "mixed", SortMetric: "requests", SortDays: 7, SortModels: []string{"gamma"}},
			want:    ModelSquareOrder{Recommended: []string{"gamma"}, Requests: []string{}, Tokens: []string{}},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			*operation_setting.GetModelSquareSetting() = tc.setting
			common.DataExportEnabled = tc.dataExport
			modelUsageCache = map[int]modelUsageCacheItem{}

			assert.Equal(t, tc.want, BuildModelSquareOrder(pricing))
		})
	}

	// The public model square gets names only, never usage figures.
	*operation_setting.GetModelSquareSetting() = operation_setting.ModelSquareSetting{SortMode: "usage", SortMetric: "requests", SortDays: 7}
	common.DataExportEnabled = true
	encoded, err := common.Marshal(BuildModelSquareOrder(pricing))
	require.NoError(t, err)
	assert.JSONEq(t, `{"recommended":["beta","Kappa","gamma","delta"],"requests":["beta","Kappa","gamma","delta"],"tokens":["Kappa","gamma","beta"]}`, string(encoded))
}

func TestGetPublicCacheTokenStats(t *testing.T) {
	database, err := gorm.Open(sqlite.Open(":memory:"), &gorm.Config{})
	require.NoError(t, err)
	sqlDB, err := database.DB()
	require.NoError(t, err)
	sqlDB.SetMaxOpenConns(1)
	require.NoError(t, database.AutoMigrate(&model.QuotaData{}, &model.Task{}))
	previousDB := model.DB
	previousDataExport := common.DataExportEnabled
	previousSetting := *operation_setting.GetPublicCacheTokenStatsSetting()
	model.DB = database
	t.Cleanup(func() {
		model.DB = previousDB
		common.DataExportEnabled = previousDataExport
		*operation_setting.GetPublicCacheTokenStatsSetting() = previousSetting
		_ = sqlDB.Close()
	})

	now := time.Now().Truncate(time.Second)
	common.DataExportEnabled = false
	stats, err := GetPublicCacheTokenStats(now)
	require.NoError(t, err)
	assert.False(t, stats.Available)
	assert.Nil(t, stats.CacheReadTokenRate)

	common.DataExportEnabled = true
	require.NoError(t, database.Create([]model.QuotaData{
		{ModelName: "alpha", CreatedAt: now.Add(-time.Hour).Unix(), TokenUsed: 100, CacheReadTokens: 25},
		{ModelName: "beta", CreatedAt: now.Add(-2 * time.Hour).Unix(), TokenUsed: 300, CacheReadTokens: 75},
		{ModelName: "old", CreatedAt: now.Add(-8 * 24 * time.Hour).Unix(), TokenUsed: 500, CacheReadTokens: 500},
	}).Error)
	stats, err = GetPublicCacheTokenStats(now)
	require.NoError(t, err)
	assert.False(t, stats.Available, "legacy rows have no reliable denominator")
	assert.Nil(t, stats.CacheReadTokenRate)
}

func TestGetPublicCacheTokenStatsDisablingExportBypassesHotCache(t *testing.T) {
	database, err := gorm.Open(sqlite.Open(":memory:"), &gorm.Config{})
	require.NoError(t, err)
	require.NoError(t, database.AutoMigrate(&model.QuotaData{}, &model.Task{}))
	previousDB, previousExport := model.DB, common.DataExportEnabled
	previousSetting := *operation_setting.GetPublicCacheTokenStatsSetting()
	model.DB, common.DataExportEnabled = database, true
	publicCacheTokenStatsCache.expiresAt = time.Time{}
	t.Cleanup(func() {
		model.DB, common.DataExportEnabled = previousDB, previousExport
		*operation_setting.GetPublicCacheTokenStatsSetting() = previousSetting
		publicCacheTokenStatsCache.expiresAt = time.Time{}
	})
	now := time.Now().Truncate(time.Second)
	*operation_setting.GetPublicCacheTokenStatsSetting() = operation_setting.PublicCacheTokenStatsSetting{MinAccounts: 1, MaxAccountContributionPercent: 100}
	require.NoError(t, database.Create(&model.QuotaData{UserID: 1, CreatedAt: now.Unix(), CacheTokenDenominator: 200, CacheReadTokens: 30, CacheTokenStatsVersion: model.CacheTokenStatsVersionNormalizedInput}).Error)
	queries := 0
	require.NoError(t, database.Callback().Query().Before("gorm:query").Register("count-cache-stats", func(*gorm.DB) { queries++ }))
	_, err = GetPublicCacheTokenStats(now)
	require.NoError(t, err)
	require.Greater(t, queries, 0)
	before := queries
	_, err = GetPublicCacheTokenStats(now.Add(time.Second))
	require.NoError(t, err)
	assert.Equal(t, before, queries, "TTL hit must not query again")
	common.DataExportEnabled = false
	stats, err := GetPublicCacheTokenStats(now.Add(time.Second))
	require.NoError(t, err)
	assert.False(t, stats.Available)
	assert.Equal(t, before, queries)
}

func TestGetPublicCacheTokenStatsUsesCompleteUTCHours(t *testing.T) {
	database, err := gorm.Open(sqlite.Open(":memory:"), &gorm.Config{})
	require.NoError(t, err)
	require.NoError(t, database.AutoMigrate(&model.QuotaData{}, &model.Task{}))
	previousDB, previousExport := model.DB, common.DataExportEnabled
	previousSetting := *operation_setting.GetPublicCacheTokenStatsSetting()
	model.DB, common.DataExportEnabled = database, true
	publicCacheTokenStatsCache.expiresAt = time.Time{}
	t.Cleanup(func() {
		model.DB, common.DataExportEnabled = previousDB, previousExport
		*operation_setting.GetPublicCacheTokenStatsSetting() = previousSetting
		publicCacheTokenStatsCache.expiresAt = time.Time{}
	})
	now := time.Date(2026, 12, 21, 12, 34, 56, 0, time.FixedZone("local", -5*3600))
	asOf := now.UTC().Truncate(time.Hour)
	for userID := 1; userID <= 10; userID++ {
		for _, row := range []model.QuotaData{
			{UserID: userID, CreatedAt: asOf.Add(-169 * time.Hour).Unix(), CacheTokenDenominator: 100, CacheReadTokens: 100, CacheTokenStatsVersion: 1},
			{UserID: userID, CreatedAt: asOf.Add(-168 * time.Hour).Unix(), CacheTokenDenominator: 100, CacheReadTokens: 10, CacheTokenStatsVersion: model.CacheTokenStatsVersionNormalizedInput},
			{UserID: userID, CreatedAt: asOf.Add(-time.Hour).Unix(), CacheTokenDenominator: 100, CacheReadTokens: 20, CacheTokenStatsVersion: model.CacheTokenStatsVersionNormalizedInput},
			{UserID: userID, CreatedAt: asOf.Unix(), CacheTokenDenominator: 100, CacheReadTokens: 100, CacheTokenStatsVersion: 1},
		} {
			require.NoError(t, database.Create(&row).Error)
		}
	}
	stats, err := GetPublicCacheTokenStats(now)
	require.NoError(t, err)
	require.True(t, stats.Available)
	assert.Equal(t, asOf.Unix(), stats.AsOf)
	require.NotNil(t, stats.CacheReadTokenRate)
	assert.Equal(t, 0.15, *stats.CacheReadTokenRate)
}

func TestGetPublicCacheTokenStatsUnknownExpiresOnlyAfterSevenDayWindow(t *testing.T) {
	database, err := gorm.Open(sqlite.Open(":memory:"), &gorm.Config{})
	require.NoError(t, err)
	require.NoError(t, database.AutoMigrate(&model.QuotaData{}, &model.Task{}))
	previousDB, previousExport := model.DB, common.DataExportEnabled
	previousSetting := *operation_setting.GetPublicCacheTokenStatsSetting()
	model.DB, common.DataExportEnabled = database, true
	InvalidatePublicCacheTokenStatsCache()
	t.Cleanup(func() {
		model.DB, common.DataExportEnabled = previousDB, previousExport
		*operation_setting.GetPublicCacheTokenStatsSetting() = previousSetting
		InvalidatePublicCacheTokenStatsCache()
	})
	*operation_setting.GetPublicCacheTokenStatsSetting() = operation_setting.PublicCacheTokenStatsSetting{MinAccounts: 10, MaxAccountContributionPercent: 25}
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	for userID := 1; userID <= 10; userID++ {
		require.NoError(t, database.Create(&model.QuotaData{UserID: userID, CreatedAt: now.Add(-time.Hour).Unix(), CacheTokenDenominator: 100, CacheReadTokens: 15, CacheTokenStatsVersion: model.CacheTokenStatsVersionNormalizedInput}).Error)
		require.NoError(t, database.Create(&model.QuotaData{UserID: userID, CreatedAt: now.Add(168 * time.Hour).Unix(), CacheTokenDenominator: 100, CacheReadTokens: 15, CacheTokenStatsVersion: model.CacheTokenStatsVersionNormalizedInput}).Error)
	}
	// This unknown is inside [asOf-168h, asOf), so it blocks the whole window.
	require.NoError(t, database.Create(&model.QuotaData{UserID: 1, CreatedAt: now.Add(-167 * time.Hour).Unix()}).Error)
	stats, err := GetPublicCacheTokenStats(now)
	require.NoError(t, err)
	assert.False(t, stats.Available)

	// At the next closed hour past its 168-hour boundary it is outside the
	// window; the same reliable population becomes publishable again.
	InvalidatePublicCacheTokenStatsCache()
	stats, err = GetPublicCacheTokenStats(now.Add(168*time.Hour + time.Hour))
	require.NoError(t, err)
	assert.True(t, stats.Available)
	require.NotNil(t, stats.CacheReadTokenRate)
	assert.InDelta(t, 0.15, *stats.CacheReadTokenRate, 0.000001)
}

func TestGetPublicCacheTokenStatsFailsClosedForPendingTerminalUsageUntilWindowExpires(t *testing.T) {
	database, err := gorm.Open(sqlite.Open(":memory:"), &gorm.Config{})
	require.NoError(t, err)
	require.NoError(t, database.AutoMigrate(&model.QuotaData{}, &model.Task{}))
	previousDB, previousExport := model.DB, common.DataExportEnabled
	previousSetting := *operation_setting.GetPublicCacheTokenStatsSetting()
	model.DB, common.DataExportEnabled = database, true
	InvalidatePublicCacheTokenStatsCache()
	t.Cleanup(func() {
		model.DB, common.DataExportEnabled = previousDB, previousExport
		*operation_setting.GetPublicCacheTokenStatsSetting() = previousSetting
		InvalidatePublicCacheTokenStatsCache()
	})
	*operation_setting.GetPublicCacheTokenStatsSetting() = operation_setting.PublicCacheTokenStatsSetting{MinAccounts: 10, MaxAccountContributionPercent: 25}
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	for userID := 1; userID <= 10; userID++ {
		require.NoError(t, database.Create(&model.QuotaData{UserID: userID, CreatedAt: now.Add(-time.Hour).Unix(), CacheTokenDenominator: 100, CacheReadTokens: 15, CacheTokenStatsVersion: model.CacheTokenStatsVersionNormalizedInput}).Error)
		require.NoError(t, database.Create(&model.QuotaData{UserID: userID, CreatedAt: now.Add(168 * time.Hour).Unix(), CacheTokenDenominator: 100, CacheReadTokens: 15, CacheTokenStatsVersion: model.CacheTokenStatsVersionNormalizedInput}).Error)
	}
	stats, err := GetPublicCacheTokenStats(now)
	require.NoError(t, err)
	require.True(t, stats.Available)
	require.NotNil(t, stats.CacheReadTokenRate)
	require.InDelta(t, 0.15, *stats.CacheReadTokenRate, 0.000001)

	pending := &model.Task{TaskID: "pending-public-window", Status: model.TaskStatusSuccess, PrivateData: model.TaskPrivateData{TerminalUsagePending: true}}
	require.NoError(t, database.Create(pending).Error)
	// Production terminal-state transitions invalidate this cache; the direct
	// fixture write mirrors that transition explicitly.
	InvalidatePublicCacheTokenStatsCache()
	stats, err = GetPublicCacheTokenStats(now.Add(time.Second))
	require.NoError(t, err)
	require.False(t, stats.Available)
	require.Nil(t, stats.CacheReadTokenRate)

	require.NoError(t, database.Delete(pending).Error)
	// The delivered v0 row continues to block the same complete UTC-hour
	// window even after the pending marker has been cleared.
	require.NoError(t, database.Create(&model.QuotaData{UserID: 1, CreatedAt: now.Add(-167 * time.Hour).Unix()}).Error)
	stats, err = GetPublicCacheTokenStats(now.Add(6 * time.Minute))
	require.NoError(t, err)
	require.False(t, stats.Available)
	require.Nil(t, stats.CacheReadTokenRate)

	stats, err = GetPublicCacheTokenStats(now.Add(169 * time.Hour))
	require.NoError(t, err)
	require.True(t, stats.Available)
	require.NotNil(t, stats.CacheReadTokenRate)
	require.InDelta(t, 0.15, *stats.CacheReadTokenRate, 0.000001)
}

func TestGetPublicCacheTokenStatsConcurrentTTLRefreshRunsOneQuerySet(t *testing.T) {
	database, err := gorm.Open(sqlite.Open(":memory:"), &gorm.Config{})
	require.NoError(t, err)
	require.NoError(t, database.AutoMigrate(&model.QuotaData{}, &model.Task{}))
	previousDB, previousExport := model.DB, common.DataExportEnabled
	previousSetting := *operation_setting.GetPublicCacheTokenStatsSetting()
	model.DB, common.DataExportEnabled = database, true
	InvalidatePublicCacheTokenStatsCache()
	t.Cleanup(func() {
		model.DB, common.DataExportEnabled = previousDB, previousExport
		*operation_setting.GetPublicCacheTokenStatsSetting() = previousSetting
		InvalidatePublicCacheTokenStatsCache()
	})
	*operation_setting.GetPublicCacheTokenStatsSetting() = operation_setting.PublicCacheTokenStatsSetting{MinAccounts: 10, MaxAccountContributionPercent: 25}
	now := time.Date(2026, 12, 21, 12, 0, 0, 0, time.UTC)
	for userID := 1; userID <= 10; userID++ {
		require.NoError(t, database.Create(&model.QuotaData{UserID: userID, CreatedAt: now.Add(-time.Hour).Unix(), CacheTokenDenominator: 100, CacheReadTokens: 25, CacheTokenStatsVersion: model.CacheTokenStatsVersionNormalizedInput}).Error)
	}
	var queries atomic.Int64
	require.NoError(t, database.Callback().Query().Before("gorm:query").Register("count-concurrent-cache-stat-refresh", func(tx *gorm.DB) {
		if tx.Statement.Table == "tasks" || tx.Statement.Table == "quota_data" {
			queries.Add(1)
		}
	}))

	var wg sync.WaitGroup
	stats := make(chan PublicCacheTokenStats, 6)
	for range 6 {
		wg.Go(func() {
			got, getErr := GetPublicCacheTokenStats(now)
			require.NoError(t, getErr)
			stats <- got
		})
	}
	wg.Wait()
	close(stats)
	for got := range stats {
		require.True(t, got.Available)
		require.NotNil(t, got.CacheReadTokenRate)
		assert.InDelta(t, 0.25, *got.CacheReadTokenRate, 0.000001)
	}
	assert.EqualValues(t, 3, queries.Load(), "one refresher executes pending plus two aggregate queries")

	queries.Store(0)
	statsAfterTTL, err := GetPublicCacheTokenStats(now.Add(publicCacheTokenStatsTTL + time.Second))
	require.NoError(t, err)
	require.True(t, statsAfterTTL.Available)
	assert.EqualValues(t, 3, queries.Load(), "the next TTL crossing also refreshes once")
}

func TestGetPublicCacheTokenStatsRequiresDiverseAccountsAndRefreshesOnConfigChange(t *testing.T) {
	database, err := gorm.Open(sqlite.Open(":memory:"), &gorm.Config{})
	require.NoError(t, err)
	require.NoError(t, database.AutoMigrate(&model.QuotaData{}, &model.Task{}))
	previousDB, previousExport := model.DB, common.DataExportEnabled
	previousSetting := *operation_setting.GetPublicCacheTokenStatsSetting()
	model.DB, common.DataExportEnabled = database, true
	InvalidatePublicCacheTokenStatsCache()
	t.Cleanup(func() {
		model.DB, common.DataExportEnabled = previousDB, previousExport
		*operation_setting.GetPublicCacheTokenStatsSetting() = previousSetting
		InvalidatePublicCacheTokenStatsCache()
	})
	now := time.Date(2026, 12, 21, 12, 34, 0, 0, time.UTC)
	asOf := now.Truncate(time.Hour)
	rows := make([]model.QuotaData, 0, 10)
	for userID := 1; userID <= 9; userID++ {
		rows = append(rows, model.QuotaData{UserID: userID, CreatedAt: asOf.Add(-time.Hour).Unix(), CacheTokenDenominator: 100, CacheReadTokens: 25, CacheTokenStatsVersion: model.CacheTokenStatsVersionNormalizedInput})
	}
	// A second key/channel for account one must not count as another account.
	rows = append(rows, model.QuotaData{UserID: 1, TokenID: 99, ChannelID: 88, CreatedAt: asOf.Add(-time.Hour).Unix(), CacheTokenDenominator: 100, CacheReadTokens: 25, CacheTokenStatsVersion: model.CacheTokenStatsVersionNormalizedInput})
	require.NoError(t, database.Create(&rows).Error)
	stats, err := GetPublicCacheTokenStats(now)
	require.NoError(t, err)
	assert.False(t, stats.Available, "nine account IDs are below the default threshold")

	require.NoError(t, database.Create(&model.QuotaData{UserID: 10, CreatedAt: asOf.Add(-time.Hour).Unix(), CacheTokenDenominator: 100, CacheReadTokens: 25, CacheTokenStatsVersion: model.CacheTokenStatsVersionNormalizedInput}).Error)
	stats, err = GetPublicCacheTokenStats(now.Add(time.Second))
	require.NoError(t, err)
	assert.False(t, stats.Available, "one account contributes 20 percent only after the tenth account; cached result remains unavailable")

	*operation_setting.GetPublicCacheTokenStatsSetting() = operation_setting.PublicCacheTokenStatsSetting{MinAccounts: 9, MaxAccountContributionPercent: 25}
	stats, err = GetPublicCacheTokenStats(now.Add(2 * time.Second))
	require.NoError(t, err)
	require.True(t, stats.Available, "configuration change bypasses the hot cache")
	require.NotNil(t, stats.CacheReadTokenRate)
	assert.Equal(t, 0.25, *stats.CacheReadTokenRate)

	// Equality passes, while 25.006 percent fails without floating-point rounding.
	assert.True(t, accountsMeetPublicCacheTokenStatsPolicy([]model.CacheTokenUsageByAccount{{UserID: 1, TokenUsed: 2500, Reliable: true}, {UserID: 2, TokenUsed: 2500, Reliable: true}, {UserID: 3, TokenUsed: 2500, Reliable: true}, {UserID: 4, TokenUsed: 2500, Reliable: true}}, 10000, 25))
	assert.False(t, accountsMeetPublicCacheTokenStatsPolicy([]model.CacheTokenUsageByAccount{{UserID: 1, TokenUsed: 25006, Reliable: true}, {UserID: 2, TokenUsed: 24998, Reliable: true}, {UserID: 3, TokenUsed: 24998, Reliable: true}, {UserID: 4, TokenUsed: 24998, Reliable: true}}, 100000, 25))
	assert.False(t, accountsMeetPublicCacheTokenStatsPolicy([]model.CacheTokenUsageByAccount{{UserID: 1, TokenUsed: 0, Reliable: true}}, 100, 25))
}
