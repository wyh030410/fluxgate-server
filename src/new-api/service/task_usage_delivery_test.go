package service

import (
	"context"
	"strconv"
	"testing"

	"github.com/QuantumNous/new-api/common"
	"github.com/QuantumNous/new-api/model"
	relaycommon "github.com/QuantumNous/new-api/relay/common"
	"github.com/stretchr/testify/require"
)

func TestSettleTaskBillingDeliversUsageOnceWithEvidenceStates(t *testing.T) {
	truncate(t)
	previousExport := common.DataExportEnabled
	common.DataExportEnabled = true
	t.Cleanup(func() { common.DataExportEnabled = previousExport })

	trustedInput, trustedRead := 200, 30
	cases := []struct {
		name    string
		result  relaycommon.TaskInfo
		denom   int64
		read    int64
		version int
	}{
		{"trusted", relaycommon.TaskInfo{TotalTokens: 300, InputTokens: &trustedInput, CacheReadTokens: &trustedRead}, 200, 30, model.CacheTokenStatsVersionNormalizedInput},
		{"not-applicable", relaycommon.TaskInfo{TotalTokens: 300, CacheInputNotApplicable: true}, 0, 0, model.CacheTokenStatsVersionNormalizedInput},
		{"unknown", relaycommon.TaskInfo{TotalTokens: 300}, 0, 0, 0},
	}
	for i, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			task := makeTask(100+i, 200+i, 500, 0, BillingSourceWallet, 0)
			task.ID = int64(1000 + i)
			task.TaskID = "logical-task-" + tc.name
			task.PrivateData.BillingContext.PerCallBilling = true
			settleTaskBillingOnComplete(context.Background(), &mockAdaptor{}, task, &tc.result)
			settleTaskBillingOnComplete(context.Background(), &mockAdaptor{}, task, &tc.result)

			var row model.QuotaData
			require.NoError(t, model.DB.Where("user_id = ?", task.UserId).First(&row).Error)
			require.Zero(t, row.Count)
			require.Zero(t, row.TokenUsed)
			require.Zero(t, row.Quota)
			require.Equal(t, tc.denom, row.CacheTokenDenominator)
			require.Equal(t, tc.read, row.CacheReadTokens)
			require.Equal(t, tc.version, row.CacheTokenStatsVersion)
			var receipts int64
			require.NoError(t, model.DB.Model(&model.TaskUsageDelivery{}).Where("logical_task_id = ?", strconv.FormatInt(task.ID, 10)).Count(&receipts).Error)
			require.EqualValues(t, 1, receipts)
		})
	}
}
