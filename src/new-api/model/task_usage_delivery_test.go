package model

import (
	"errors"
	"sync"
	"testing"

	commonRelay "github.com/QuantumNous/new-api/relay/common"
	"github.com/stretchr/testify/require"
)

func taskUsageDeliveryParams(id string) TaskUsageDeliveryParams {
	return TaskUsageDeliveryParams{
		LogicalTaskID: id,
		QuotaDataLogParams: QuotaDataLogParams{
			UserID: 71, Username: "usage-user", ModelName: "task-model", CreatedAt: 7201,
			Quota: 12, TokenUsed: 200, CacheReadTokens: 30, CacheTokenDenominator: 200,
			CacheTokenStatsVersion: CacheTokenStatsVersionNormalizedInput,
		},
	}
}

func TestDeliverTaskUsageIsDurableAndExactlyOnce(t *testing.T) {
	truncateTables(t)
	require.NoError(t, DB.Exec("DELETE FROM task_usage_deliveries").Error)
	require.NoError(t, DB.Exec("DELETE FROM quota_data").Error)

	params := taskUsageDeliveryParams("local-task-1")
	require.NoError(t, DeliverTaskUsage(params))
	require.NoError(t, DeliverTaskUsage(params))

	var receipts, rows int64
	require.NoError(t, DB.Model(&TaskUsageDelivery{}).Count(&receipts).Error)
	require.NoError(t, DB.Model(&QuotaData{}).Count(&rows).Error)
	require.EqualValues(t, 1, receipts)
	require.EqualValues(t, 1, rows)
}

func TestDeliverTaskUsageRollsBackAtBothFailureBoundaries(t *testing.T) {
	for _, stage := range []string{"before-bucket", "after-bucket-before-confirm"} {
		t.Run(stage, func(t *testing.T) {
			truncateTables(t)
			require.NoError(t, DB.Exec("DELETE FROM task_usage_deliveries").Error)
			require.NoError(t, DB.Exec("DELETE FROM quota_data").Error)
			calls := 0
			taskUsageDeliveryAfterInsert = func() error {
				calls++
				if (stage == "before-bucket" && calls == 1) || (stage == "after-bucket-before-confirm" && calls == 2) {
					return errors.New("injected failure")
				}
				return nil
			}
			t.Cleanup(func() { taskUsageDeliveryAfterInsert = nil })

			require.Error(t, DeliverTaskUsage(taskUsageDeliveryParams("failure-"+stage)))
			var receipts, rows int64
			require.NoError(t, DB.Model(&TaskUsageDelivery{}).Count(&receipts).Error)
			require.NoError(t, DB.Model(&QuotaData{}).Count(&rows).Error)
			require.Zero(t, receipts)
			require.Zero(t, rows)
		})
	}
}

func TestDeliverTaskUsageConcurrentDuplicateHasOneContribution(t *testing.T) {
	truncateTables(t)
	require.NoError(t, DB.Exec("DELETE FROM task_usage_deliveries").Error)
	require.NoError(t, DB.Exec("DELETE FROM quota_data").Error)

	params := taskUsageDeliveryParams("local-task-concurrent")
	var wg sync.WaitGroup
	errs := make(chan error, 2)
	for range 2 {
		wg.Go(func() { errs <- DeliverTaskUsage(params) })
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		require.NoError(t, err)
	}
	var row QuotaData
	require.NoError(t, DB.First(&row).Error)
	require.Equal(t, 200, row.TokenUsed)
	require.EqualValues(t, 30, row.CacheReadTokens)
}

func TestDeliverPendingTerminalUsageRollsBackWhenMarkerClearFails(t *testing.T) {
	truncateTables(t)
	require.NoError(t, DB.Exec("DELETE FROM task_usage_deliveries").Error)
	require.NoError(t, DB.Exec("DELETE FROM quota_data").Error)

	task := &Task{
		TaskID: "pending-terminal-usage",
		Status: TaskStatusSuccess,
		PrivateData: TaskPrivateData{
			TerminalUsagePending: true,
			TerminalUsage:        &commonRelay.TaskInfo{},
		},
	}
	require.NoError(t, DB.Create(task).Error)
	params := taskUsageDeliveryParams("pending-terminal-usage")
	taskUsageDeliveryBeforeClear = func() error { return errors.New("injected marker clear failure") }
	t.Cleanup(func() { taskUsageDeliveryBeforeClear = nil })
	require.Error(t, DeliverPendingTerminalUsage(task.ID, params))

	var persisted Task
	require.NoError(t, DB.First(&persisted, task.ID).Error)
	require.True(t, persisted.PrivateData.TerminalUsagePending)
	require.NotNil(t, persisted.PrivateData.TerminalUsage)
	var receipts, rows int64
	require.NoError(t, DB.Model(&TaskUsageDelivery{}).Count(&receipts).Error)
	require.NoError(t, DB.Model(&QuotaData{}).Count(&rows).Error)
	require.Zero(t, receipts)
	require.Zero(t, rows)

	taskUsageDeliveryBeforeClear = nil
	require.NoError(t, DeliverPendingTerminalUsage(task.ID, params))
	require.NoError(t, DeliverPendingTerminalUsage(task.ID, params))
	persisted = Task{}
	require.NoError(t, DB.First(&persisted, task.ID).Error)
	require.False(t, persisted.PrivateData.TerminalUsagePending)
	require.Nil(t, persisted.PrivateData.TerminalUsage)
	require.NoError(t, DB.Model(&TaskUsageDelivery{}).Count(&receipts).Error)
	require.NoError(t, DB.Model(&QuotaData{}).Count(&rows).Error)
	require.EqualValues(t, 1, receipts)
	require.EqualValues(t, 1, rows)
}
