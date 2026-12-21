package service

import (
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

func TestBuildModelSquareOrder(t *testing.T) {
	database, err := gorm.Open(sqlite.Open(":memory:"), &gorm.Config{})
	require.NoError(t, err)
	sqlDB, err := database.DB()
	require.NoError(t, err)
	sqlDB.SetMaxOpenConns(1)
	require.NoError(t, database.AutoMigrate(&model.QuotaData{}))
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
	require.NoError(t, database.AutoMigrate(&model.QuotaData{}))
	previousDB := model.DB
	previousDataExport := common.DataExportEnabled
	model.DB = database
	t.Cleanup(func() {
		model.DB = previousDB
		common.DataExportEnabled = previousDataExport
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
	require.NoError(t, database.AutoMigrate(&model.QuotaData{}))
	previousDB, previousExport := model.DB, common.DataExportEnabled
	model.DB, common.DataExportEnabled = database, true
	publicCacheTokenStatsCache.expiresAt = time.Time{}
	t.Cleanup(func() {
		model.DB, common.DataExportEnabled = previousDB, previousExport
		publicCacheTokenStatsCache.expiresAt = time.Time{}
	})
	now := time.Now().Truncate(time.Second)
	require.NoError(t, database.Create(&model.QuotaData{CreatedAt: now.Unix(), CacheTokenDenominator: 200, CacheReadTokens: 30, CacheTokenStatsVersion: 1}).Error)
	queries := 0
	require.NoError(t, database.Callback().Row().Before("gorm:row").Register("count-cache-stats", func(*gorm.DB) { queries++ }))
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
	require.NoError(t, database.AutoMigrate(&model.QuotaData{}))
	previousDB, previousExport := model.DB, common.DataExportEnabled
	model.DB, common.DataExportEnabled = database, true
	publicCacheTokenStatsCache.expiresAt = time.Time{}
	t.Cleanup(func() {
		model.DB, common.DataExportEnabled = previousDB, previousExport
		publicCacheTokenStatsCache.expiresAt = time.Time{}
	})
	now := time.Date(2026, 12, 21, 12, 34, 56, 0, time.FixedZone("local", -5*3600))
	asOf := now.UTC().Truncate(time.Hour)
	for _, row := range []model.QuotaData{
		{CreatedAt: asOf.Add(-169 * time.Hour).Unix(), CacheTokenDenominator: 100, CacheReadTokens: 100, CacheTokenStatsVersion: 1},
		{CreatedAt: asOf.Add(-168 * time.Hour).Unix(), CacheTokenDenominator: 100, CacheReadTokens: 10, CacheTokenStatsVersion: 1},
		{CreatedAt: asOf.Add(-time.Hour).Unix(), CacheTokenDenominator: 100, CacheReadTokens: 20, CacheTokenStatsVersion: 1},
		{CreatedAt: asOf.Unix(), CacheTokenDenominator: 100, CacheReadTokens: 100, CacheTokenStatsVersion: 1},
	} {
		require.NoError(t, database.Create(&row).Error)
	}
	stats, err := GetPublicCacheTokenStats(now)
	require.NoError(t, err)
	require.True(t, stats.Available)
	assert.Equal(t, asOf.Unix(), stats.AsOf)
	require.NotNil(t, stats.CacheReadTokenRate)
	assert.Equal(t, 0.15, *stats.CacheReadTokenRate)
}
