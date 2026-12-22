package model

import (
	"errors"

	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

// taskRefundObligationBeforeInsert is test-only fault injection.
var taskRefundObligationBeforeInsert func() error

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
