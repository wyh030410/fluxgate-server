package model

import (
	"errors"
	"time"

	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

// TaskUsageDelivery is the durable, once-only record for a terminal task's
// dashboard usage. LogicalTaskID is deliberately the local task primary key:
// upstream task IDs can be absent or reused by different task plugins.
type TaskUsageDelivery struct {
	ID            int64  `gorm:"primaryKey"`
	LogicalTaskID string `gorm:"type:varchar(191);uniqueIndex"`
	CreatedAt     int64  `gorm:"index"`
}

// TaskUsageDeliveryParams is the immutable hourly usage contribution produced
// by one logical task. It is written directly rather than through the volatile
// dashboard cache so its receipt and contribution commit together.
type TaskUsageDeliveryParams struct {
	LogicalTaskID string
	// CacheEvidenceOnly keeps the task's established traffic, request-count,
	// and quota export in its billing-log path. This durable row contributes
	// only independently verified cache evidence.
	CacheEvidenceOnly bool
	QuotaDataLogParams
}

// taskUsageDeliveryAfterInsert is test-only fault injection for the two
// transaction boundaries. Production leaves it nil.
var taskUsageDeliveryAfterInsert func() error

// taskUsageDeliveryBeforeClear is test-only fault injection for the final
// recovery-marker update. Production leaves it nil.
var taskUsageDeliveryBeforeClear func() error

// DeliverTaskUsage records a task contribution at most once. The receipt and
// quota_data row share DB and one transaction, so a failure cannot leave only
// one of them committed. A duplicate logical task is a successful no-op.
func DeliverTaskUsage(params TaskUsageDeliveryParams) error {
	if params.LogicalTaskID == "" {
		return errors.New("logical task id is required")
	}
	return DB.Transaction(func(tx *gorm.DB) error {
		return DeliverTaskUsageTx(tx, params)
	})
}

// DeliverTaskUsageTx is DeliverTaskUsage for a caller which already owns the
// transaction that makes a task terminal. Keeping the receipt, its evidence,
// and the terminal status in one transaction means a failed evidence write is
// retryable: the task remains non-terminal and polling can safely try again.
func DeliverTaskUsageTx(tx *gorm.DB, params TaskUsageDeliveryParams) error {
	if tx == nil {
		return errors.New("task usage delivery transaction is required")
	}
	if params.LogicalTaskID == "" {
		return errors.New("logical task id is required")
	}
	receipt := TaskUsageDelivery{LogicalTaskID: params.LogicalTaskID, CreatedAt: time.Now().Unix()}
	result := tx.Clauses(clause.OnConflict{
		Columns:   []clause.Column{{Name: "logical_task_id"}},
		DoNothing: true,
	}).Create(&receipt)
	if result.Error != nil {
		return result.Error
	}
	if result.RowsAffected == 0 {
		return nil
	}
	if taskUsageDeliveryAfterInsert != nil {
		if err := taskUsageDeliveryAfterInsert(); err != nil {
			return err
		}
	}

	createdAt := params.QuotaDataLogParams.CreatedAt
	createdAt -= createdAt % 3600
	count := 1
	if params.CacheEvidenceOnly {
		count = 0
	}
	row := QuotaData{
		UserID:                 params.UserID,
		Username:               params.Username,
		ModelName:              params.ModelName,
		CreatedAt:              createdAt,
		UseGroup:               params.UseGroup,
		TokenID:                params.TokenID,
		ChannelID:              params.ChannelID,
		NodeName:               params.NodeName,
		Count:                  count,
		Quota:                  params.Quota,
		TokenUsed:              params.TokenUsed,
		CacheReadTokens:        max(0, params.CacheReadTokens),
		CacheCreationTokens:    max(0, params.CacheCreationTokens),
		CacheTokenDenominator:  max(0, params.CacheTokenDenominator),
		CacheTokenStatsVersion: params.CacheTokenStatsVersion,
	}
	if err := tx.Create(&row).Error; err != nil {
		return err
	}
	if taskUsageDeliveryAfterInsert != nil {
		if err := taskUsageDeliveryAfterInsert(); err != nil {
			return err
		}
	}
	return nil
}

// DeliverPendingTerminalUsage atomically commits a pending terminal task's
// receipt/evidence and clears its private recovery marker.
func DeliverPendingTerminalUsage(taskID int64, params TaskUsageDeliveryParams) error {
	return DB.Transaction(func(tx *gorm.DB) error {
		var task Task
		if err := tx.First(&task, taskID).Error; err != nil {
			return err
		}
		if !task.PrivateData.TerminalUsagePending {
			return nil
		}
		if err := DeliverTaskUsageTx(tx, params); err != nil {
			return err
		}
		if taskUsageDeliveryBeforeClear != nil {
			if err := taskUsageDeliveryBeforeClear(); err != nil {
				return err
			}
		}
		task.PrivateData.TerminalUsagePending = false
		task.PrivateData.TerminalUsage = nil
		return tx.Model(&Task{}).Where("id = ?", task.ID).Update("private_data", task.PrivateData).Error
	})
}
