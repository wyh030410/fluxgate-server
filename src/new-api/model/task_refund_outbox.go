package model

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
