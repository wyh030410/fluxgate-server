package model

import (
	"errors"

	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

// taskRefundObligationBeforeInsert is test-only fault injection.
var taskRefundObligationBeforeInsert func() error
var taskRefundExecutorBeforeCommit func() error

// TaskRefundObligation is the main-database durable record of a refund that
// became due with a task terminal transition. RefundID is derived from the
// local task and original pre-consume record by the caller and is never
// supplied by a client or plugin.
//
// This type is intentionally passive in this migration-only change. A later
// executor will claim it transactionally before changing any balances.
type TaskRefundObligation struct {
	ID        int64  `gorm:"primaryKey"`
	RefundID  string `gorm:"type:varchar(191);not null;uniqueIndex"`
	TaskID    int64  `gorm:"not null;uniqueIndex"`
	Quota     int    `gorm:"not null"`
	Reason    string `gorm:"type:text;not null"`
	State     string `gorm:"type:varchar(32);not null;default:'pending';index"`
	CreatedAt int64  `gorm:"not null;index"`
	UpdatedAt int64  `gorm:"not null"`
}

// TaskRefundLogOutbox records a main-database log delivery obligation. It is
// separate from the accounting obligation so a LOG_DB outage can be retried
// without reapplying balances.
type TaskRefundLogOutbox struct {
	ID        int64  `gorm:"primaryKey"`
	RefundID  string `gorm:"type:varchar(191);not null;uniqueIndex"`
	State     string `gorm:"type:varchar(32);not null;default:'pending';index"`
	CreatedAt int64  `gorm:"not null;index"`
	UpdatedAt int64  `gorm:"not null"`
}

// TaskRefundLogReceipt belongs to LOG_DB. Its unique refund ID lets the log
// receiver make repeated deliveries a no-op without changing historical logs.
type TaskRefundLogReceipt struct {
	ID        int64  `gorm:"primaryKey"`
	RefundID  string `gorm:"type:varchar(191);not null;uniqueIndex"`
	CreatedAt int64  `gorm:"not null;index"`
}

// TaskAccountingReceipt records an actual task-attributed cumulative usage
// event. It is absent for new tasks that were only pre-consumed.
type TaskAccountingReceipt struct {
	ID           int64  `gorm:"primaryKey"`
	TaskID       int64  `gorm:"not null;uniqueIndex:idx_task_accounting_event"`
	Event        string `gorm:"type:varchar(64);not null;uniqueIndex:idx_task_accounting_event"`
	UserID       int    `gorm:"not null"`
	ChannelID    int    `gorm:"not null"`
	Quota        int    `gorm:"not null"`
	RequestCount int    `gorm:"not null"`
}

// ApplyTaskAccountingEvent atomically records a task event and applies exactly
// its persisted counter deltas. A duplicate event is a successful no-op.
func ApplyTaskAccountingEvent(taskID int64, event string, userID, channelID, quota, requests int) error {
	return DB.Transaction(func(tx *gorm.DB) error {
		r := tx.Clauses(clause.OnConflict{Columns: []clause.Column{{Name: "task_id"}, {Name: "event"}}, DoNothing: true}).Create(&TaskAccountingReceipt{TaskID: taskID, Event: event, UserID: userID, ChannelID: channelID, Quota: quota, RequestCount: requests})
		if r.Error != nil {
			return r.Error
		}
		if r.RowsAffected == 0 {
			var existing TaskAccountingReceipt
			if err := tx.Where("task_id = ? AND event = ?", taskID, event).First(&existing).Error; err != nil {
				return err
			}
			if existing.UserID != userID || existing.ChannelID != channelID || existing.Quota != quota || existing.RequestCount != requests {
				return errors.New("task accounting event conflicts with existing receipt")
			}
			return nil
		}
		var users, channels int64
		if err := tx.Model(&User{}).Where("id = ?", userID).Count(&users).Error; err != nil || users != 1 {
			if err != nil {
				return err
			}
			return errors.New("task accounting user not found")
		}
		if err := tx.Model(&Channel{}).Where("id = ?", channelID).Count(&channels).Error; err != nil || channels != 1 {
			if err != nil {
				return err
			}
			return errors.New("task accounting channel not found")
		}
		if err := tx.Model(&User{}).Where("id = ?", userID).Updates(map[string]any{"used_quota": gorm.Expr("used_quota + ?", quota), "request_count": gorm.Expr("request_count + ?", requests)}).Error; err != nil {
			return err
		}
		return tx.Model(&Channel{}).Where("id = ?", channelID).Update("used_quota", gorm.Expr("used_quota + ?", quota)).Error
	})
}

// CommitTerminalTaskWithRefundObligation is the CAS winner's atomic boundary:
// terminal state/snapshot and the immutable refund obligation either commit
// together or neither does. The caller decides eligibility before invoking it.
func CommitTerminalTaskWithRefundObligation(task *Task, fromStatus TaskStatus, obligation *TaskRefundObligation) (bool, error) {
	if task == nil || obligation == nil || obligation.RefundID == "" {
		return false, errors.New("task refund obligation is required")
	}
	returnResult := false
	err := DB.Transaction(func(tx *gorm.DB) error {
		won, err := task.UpdateWithStatusTx(tx, fromStatus)
		if err != nil || !won {
			return err
		}
		obligation.TaskID = task.ID
		if taskRefundObligationBeforeInsert != nil {
			if err := taskRefundObligationBeforeInsert(); err != nil {
				return err
			}
		}
		result := tx.Clauses(clause.OnConflict{Columns: []clause.Column{{Name: "refund_id"}}, DoNothing: true}).Create(obligation)
		if result.Error != nil {
			return result.Error
		}
		if result.RowsAffected != 1 {
			return errors.New("refund obligation already exists")
		}
		returnResult = true
		return nil
	})
	return returnResult, err
}

// ExecuteWalletTaskRefund applies a persisted wallet refund exactly once. It
// deliberately handles only wallet obligations; subscription execution is a
// separate transaction-aware follow-up.
func ExecuteWalletTaskRefund(refundID string) error {
	return DB.Transaction(func(tx *gorm.DB) error {
		var obligation TaskRefundObligation
		if err := tx.Clauses(clause.Locking{Strength: "UPDATE"}).Where("refund_id = ?", refundID).First(&obligation).Error; err != nil {
			return err
		}
		if obligation.State == "completed" {
			return nil
		}
		var task Task
		if err := tx.Clauses(clause.Locking{Strength: "UPDATE"}).First(&task, obligation.TaskID).Error; err != nil {
			return err
		}
		if task.PrivateData.BillingSource == "subscription" {
			return errors.New("subscription refund requires subscription executor")
		}
		if task.Quota != obligation.Quota {
			return errors.New("refund quota no longer matches task")
		}
		// Pre-consume reserves wallet/token quota, but it does not necessarily
		// write cumulative usage.  Only reverse the durable, task-attributed
		// deltas that actually committed.  In particular, an obligation created
		// before the consume event must not erase another request's statistics.
		var receipts []TaskAccountingReceipt
		if err := tx.Where("task_id = ?", task.ID).Find(&receipts).Error; err != nil {
			return err
		}
		usedQuota, requestCount := 0, 0
		for _, receipt := range receipts {
			if receipt.UserID != task.UserId || receipt.ChannelID != task.ChannelId {
				return errors.New("task accounting receipt ownership mismatch")
			}
			usedQuota += receipt.Quota
			requestCount += receipt.RequestCount
		}
		result := tx.Model(&User{}).Where("id = ?", task.UserId).Update("quota", gorm.Expr("quota + ?", obligation.Quota))
		if result.Error != nil {
			return result.Error
		}
		if result.RowsAffected != 1 {
			return errors.New("refund wallet user not found")
		}
		if task.PrivateData.TokenId > 0 {
			if err := tx.Model(&Token{}).Where("id = ?", task.PrivateData.TokenId).Updates(map[string]any{"remain_quota": gorm.Expr("remain_quota + ?", obligation.Quota), "used_quota": gorm.Expr("used_quota - ?", obligation.Quota)}).Error; err != nil {
				return err
			}
		}
		if err := tx.Model(&User{}).Where("id = ?", task.UserId).Updates(map[string]any{
			"used_quota":    gorm.Expr("used_quota - ?", usedQuota),
			"request_count": gorm.Expr("request_count - ?", requestCount),
		}).Error; err != nil {
			return err
		}
		if err := tx.Model(&Channel{}).Where("id = ?", task.ChannelId).Update("used_quota", gorm.Expr("used_quota - ?", usedQuota)).Error; err != nil {
			return err
		}
		if err := tx.Model(&Task{}).Where("id = ?", task.ID).Update("quota", 0).Error; err != nil {
			return err
		}
		if err := tx.Model(&TaskRefundObligation{}).Where("id = ?", obligation.ID).Update("state", "completed").Error; err != nil {
			return err
		}
		if err := tx.Clauses(clause.OnConflict{Columns: []clause.Column{{Name: "refund_id"}}, DoNothing: true}).Create(&TaskRefundLogOutbox{RefundID: refundID, State: "pending"}).Error; err != nil {
			return err
		}
		if taskRefundExecutorBeforeCommit != nil {
			return taskRefundExecutorBeforeCommit()
		}
		return nil
	})
}
