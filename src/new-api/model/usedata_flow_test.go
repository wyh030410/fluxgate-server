package model

import (
	"math"
	"testing"

	"github.com/QuantumNous/new-api/common"
	"github.com/glebarez/sqlite"
	"github.com/stretchr/testify/require"
	"gorm.io/gorm"
)

func TestGetCacheTokenUsageByAccountRejectsDatabaseSumOverflow(t *testing.T) {
	previousDB := DB
	db, err := gorm.Open(sqlite.Open(":memory:"), &gorm.Config{})
	require.NoError(t, err)
	require.NoError(t, db.AutoMigrate(&QuotaData{}))
	DB = db
	t.Cleanup(func() { DB = previousDB })
	require.NoError(t, db.Create([]QuotaData{
		{UserID: 1, CreatedAt: 1, CacheTokenDenominator: math.MaxInt64, CacheTokenStatsVersion: CacheTokenStatsVersionNormalizedInput},
		{UserID: 1, CreatedAt: 2, CacheTokenDenominator: 1, CacheTokenStatsVersion: CacheTokenStatsVersionNormalizedInput},
	}).Error)
	_, err = GetCacheTokenUsageByAccount(0, 0)
	require.ErrorIs(t, err, ErrCacheTokenUsageOverflow)
}

func TestCacheTokenStatsMixedBucketIsolatedAcrossWriteOrder(t *testing.T) {
	previousDB := DB
	for _, order := range [][]QuotaDataLogParams{
		{{UserID: 7, ModelName: "m", CreatedAt: 3601, CacheTokenDenominator: 200, CacheReadTokens: 30, CacheTokenStatsVersion: 1}, {UserID: 7, ModelName: "m", CreatedAt: 3602}},
		{{UserID: 7, ModelName: "m", CreatedAt: 3602}, {UserID: 7, ModelName: "m", CreatedAt: 3601, CacheTokenDenominator: 200, CacheReadTokens: 30, CacheTokenStatsVersion: 1}},
	} {
		db, err := gorm.Open(sqlite.Open(":memory:"), &gorm.Config{})
		require.NoError(t, err)
		require.NoError(t, db.AutoMigrate(&QuotaData{}))
		DB = db
		CacheQuotaDataLock.Lock()
		CacheQuotaData = make(map[string]*QuotaData)
		CacheQuotaDataLock.Unlock()
		for _, params := range order {
			LogQuotaData(params)
		}
		SaveQuotaDataCache()
		total, err := GetCacheTokenUsageTotal(3600, 7200)
		require.NoError(t, err)
		require.False(t, total.Reliable)
		sqlDB, err := db.DB()
		require.NoError(t, err)
		require.NoError(t, sqlDB.Close())
	}
	DB = previousDB
}

func TestRecordTaskBillingLogVersionsOnlyTrustedUsage(t *testing.T) {
	truncateTables(t)
	require.NoError(t, DB.Exec("DELETE FROM quota_data").Error)
	previousExport := common.DataExportEnabled
	previousCache := CacheQuotaData
	common.DataExportEnabled = true
	CacheQuotaData = make(map[string]*QuotaData)
	t.Cleanup(func() {
		common.DataExportEnabled = previousExport
		CacheQuotaData = previousCache
	})
	require.NoError(t, DB.Create(&User{Id: 91, Username: "task-user"}).Error)

	RecordTaskBillingLog(RecordTaskBillingLogParams{UserId: 91, LogType: LogTypeConsume, ModelName: "task-model", Other: NewLogOther(), UsageTokens: 120})
	SaveQuotaDataCache()
	var trusted QuotaData
	require.NoError(t, DB.Where("user_id = ?", 91).First(&trusted).Error)
	require.Equal(t, 120, trusted.TokenUsed)
	require.Zero(t, trusted.CacheTokenDenominator)
	require.Zero(t, trusted.CacheTokenStatsVersion)

	CacheQuotaData = make(map[string]*QuotaData)
	RecordTaskBillingLog(RecordTaskBillingLogParams{UserId: 91, LogType: LogTypeConsume, ModelName: "unknown-task", Other: NewLogOther()})
	SaveQuotaDataCache()
	var unknown QuotaData
	require.NoError(t, DB.Where("model_name = ?", "unknown-task").First(&unknown).Error)
	require.Zero(t, unknown.CacheTokenDenominator)
	require.Zero(t, unknown.CacheTokenStatsVersion)
}

func seedFlowQuotaData(t *testing.T, quotaData QuotaData) {
	t.Helper()
	require.NoError(t, DB.Create(&quotaData).Error)
}

func seedFlowLookupData(t *testing.T) {
	t.Helper()
	require.NoError(t, DB.Create(&Channel{Id: 1, Name: "east"}).Error)
	require.NoError(t, DB.Create(&Channel{Id: 2, Name: "west"}).Error)
	require.NoError(t, DB.Create(&Token{Id: 11, UserId: 1, Key: "sk-primary", Name: "primary"}).Error)
	require.NoError(t, DB.Create(&Token{Id: 22, UserId: 2, Key: "sk-backup", Name: "backup"}).Error)
	require.NoError(t, DB.Delete(&Token{Id: 11}).Error)
}

func TestGetFlowQuotaDataUsesQuotaDataRoleSpecificDimensions(t *testing.T) {
	truncateTables(t)
	require.NoError(t, DB.Exec("DELETE FROM quota_data").Error)
	seedFlowLookupData(t)

	seedFlowQuotaData(t, QuotaData{
		UserID:    1,
		Username:  "alice",
		NodeName:  "node-a",
		TokenID:   11,
		UseGroup:  "vip",
		ModelName: "gpt-a",
		ChannelID: 1,
		CreatedAt: 1000,
		Count:     2,
		Quota:     100,
		TokenUsed: 40,
	})
	seedFlowQuotaData(t, QuotaData{
		UserID:    1,
		Username:  "alice",
		NodeName:  "node-a",
		TokenID:   11,
		UseGroup:  "vip",
		ModelName: "gpt-a",
		ChannelID: 1,
		CreatedAt: 1100,
		Count:     1,
		Quota:     50,
		TokenUsed: 20,
	})
	seedFlowQuotaData(t, QuotaData{
		UserID:    1,
		Username:  "alice",
		NodeName:  "node-a",
		TokenID:   11,
		UseGroup:  "vip",
		ModelName: "gpt-a",
		ChannelID: 2,
		CreatedAt: 1200,
		Count:     1,
		Quota:     25,
		TokenUsed: 10,
	})
	seedFlowQuotaData(t, QuotaData{
		UserID:    2,
		Username:  "bob",
		NodeName:  "node-b",
		TokenID:   22,
		UseGroup:  "default",
		ModelName: "gpt-b",
		ChannelID: 1,
		CreatedAt: 1300,
		Count:     3,
		Quota:     70,
		TokenUsed: 30,
	})
	seedFlowQuotaData(t, QuotaData{
		UserID:    1,
		Username:  "alice",
		ModelName: "legacy",
		CreatedAt: 1400,
		Count:     99,
		Quota:     999,
		TokenUsed: 999,
	})

	rootRows, err := GetFlowQuotaData(900, 2000, "", 0, common.RoleRootUser)
	require.NoError(t, err)
	require.Len(t, rootRows, 3)
	// Token 11 was soft-deleted, so its name is intentionally left empty for the
	// frontend to render a localized "deleted (id)" label instead.
	require.Equal(t, FlowQuotaData{
		UserID:      1,
		Username:    "alice",
		NodeName:    "node-a",
		TokenID:     11,
		TokenName:   "",
		UseGroup:    "vip",
		ChannelID:   1,
		ChannelName: "east",
		ModelName:   "gpt-a",
		TokenUsed:   60,
		Count:       3,
		Quota:       150,
	}, *rootRows[0])
	// A token that still exists resolves to its current name.
	require.Equal(t, 22, rootRows[1].TokenID)
	require.Equal(t, "backup", rootRows[1].TokenName)

	adminRows, err := GetFlowQuotaData(900, 2000, "alice", 0, common.RoleAdminUser)
	require.NoError(t, err)
	require.Len(t, adminRows, 2)
	require.Equal(t, 0, adminRows[0].TokenID)
	require.Empty(t, adminRows[0].TokenName)
	require.Empty(t, adminRows[0].NodeName)
	require.Equal(t, "alice", adminRows[0].Username)
	require.Equal(t, "vip", adminRows[0].UseGroup)
	require.Equal(t, "east", adminRows[0].ChannelName)
	require.Equal(t, 150, adminRows[0].Quota)

	selfRows, err := GetFlowQuotaData(900, 2000, "", 1, common.RoleCommonUser)
	require.NoError(t, err)
	require.Len(t, selfRows, 1)
	require.Empty(t, selfRows[0].Username)
	require.Equal(t, 0, selfRows[0].ChannelID)
	require.Empty(t, selfRows[0].ChannelName)
	require.Empty(t, selfRows[0].TokenName)
	require.Equal(t, "vip", selfRows[0].UseGroup)
	require.Equal(t, 175, selfRows[0].Quota)
}

func TestLogQuotaDataSplitsRowsByUseGroupTokenChannelAndNode(t *testing.T) {
	require.NoError(t, DB.Exec("DELETE FROM quota_data").Error)
	CacheQuotaDataLock.Lock()
	CacheQuotaData = make(map[string]*QuotaData)
	CacheQuotaDataLock.Unlock()

	LogQuotaData(QuotaDataLogParams{
		UserID:    1,
		Username:  "alice",
		ModelName: "gpt-a",
		CreatedAt: 3661,
		UseGroup:  "vip",
		TokenID:   11,
		ChannelID: 1,
		NodeName:  "node-a",
		Quota:     100,
		TokenUsed: 40,
	})
	LogQuotaData(QuotaDataLogParams{
		UserID:    1,
		Username:  "alice",
		ModelName: "gpt-a",
		CreatedAt: 3700,
		UseGroup:  "vip",
		TokenID:   11,
		ChannelID: 1,
		NodeName:  "node-a",
		Quota:     50,
		TokenUsed: 20,
	})
	LogQuotaData(QuotaDataLogParams{
		UserID:    1,
		Username:  "alice",
		ModelName: "gpt-a",
		CreatedAt: 3700,
		UseGroup:  "default",
		TokenID:   11,
		ChannelID: 1,
		NodeName:  "node-a",
		Quota:     25,
		TokenUsed: 10,
	})

	SaveQuotaDataCache()

	var rows []QuotaData
	require.NoError(t, DB.Order("quota DESC").Find(&rows).Error)
	require.Len(t, rows, 2)
	require.Equal(t, int64(3600), rows[0].CreatedAt)
	require.Equal(t, "vip", rows[0].UseGroup)
	require.Equal(t, 11, rows[0].TokenID)
	require.Equal(t, 1, rows[0].ChannelID)
	require.Equal(t, "node-a", rows[0].NodeName)
	require.Equal(t, 2, rows[0].Count)
	require.Equal(t, 150, rows[0].Quota)
	require.Equal(t, 60, rows[0].TokenUsed)
	require.Equal(t, "default", rows[1].UseGroup)
	require.Equal(t, 25, rows[1].Quota)
}

func TestCacheTokenStatsVersionRejectsMixedLegacyBucket(t *testing.T) {
	truncateTables(t)
	require.NoError(t, DB.AutoMigrate(&QuotaData{}))
	require.NoError(t, DB.AutoMigrate(&QuotaData{}))
	seedFlowQuotaData(t, QuotaData{UserID: 1, Username: "legacy", ModelName: "m", CreatedAt: 3600, TokenUsed: 170})
	LogQuotaData(QuotaDataLogParams{UserID: 1, Username: "legacy", ModelName: "m", CreatedAt: 3601, CacheReadTokens: 30, CacheTokenDenominator: 200, CacheTokenStatsVersion: CacheTokenStatsVersionNormalizedInput})
	SaveQuotaDataCache()
	total, err := GetCacheTokenUsageTotal(3600, 7200)
	require.NoError(t, err)
	require.False(t, total.Reliable)

	require.NoError(t, DB.Exec("DELETE FROM quota_data").Error)
	LogQuotaData(QuotaDataLogParams{UserID: 1, Username: "new", ModelName: "m", CreatedAt: 3600, CacheReadTokens: 30, CacheTokenDenominator: 200, CacheTokenStatsVersion: CacheTokenStatsVersionNormalizedInput})
	SaveQuotaDataCache()
	total, err = GetCacheTokenUsageTotal(3600, 7200)
	require.NoError(t, err)
	require.True(t, total.Reliable)
	require.Equal(t, int64(200), total.TokenUsed)
	require.Equal(t, int64(30), total.CacheReadTokens)
}

func TestCacheTokenStatsMergesHourlyV2Writes(t *testing.T) {
	truncateTables(t)
	require.NoError(t, DB.Exec("DELETE FROM quota_data").Error)
	CacheQuotaDataLock.Lock()
	CacheQuotaData = make(map[string]*QuotaData)
	CacheQuotaDataLock.Unlock()
	for _, params := range []QuotaDataLogParams{
		{UserID: 1, Username: "new", ModelName: "m", CreatedAt: 3601, CacheReadTokens: 200, CacheTokenDenominator: 1100, CacheTokenStatsVersion: CacheTokenStatsVersionNormalizedInput},
		{UserID: 1, Username: "new", ModelName: "m", CreatedAt: 3659, CacheTokenDenominator: 900, CacheTokenStatsVersion: CacheTokenStatsVersionNormalizedInput},
	} {
		LogQuotaData(params)
	}
	SaveQuotaDataCache()
	total, err := GetCacheTokenUsageTotal(3600, 7200)
	require.NoError(t, err)
	require.True(t, total.Reliable)
	require.Equal(t, int64(2000), total.TokenUsed)
	require.Equal(t, int64(200), total.CacheReadTokens)
}
