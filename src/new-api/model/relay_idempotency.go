package model

import (
	"errors"

	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

var (
	ErrRelayIdempotencyDuplicate = errors.New("relay idempotency request already accepted")
	ErrRelayIdempotencyConflict  = errors.New("relay idempotency key conflicts with different request parameters")
)

// AcquireRelayIdempotency atomically admits one account-scoped relay request.
// Call ReleaseRelayIdempotency on every failure so a safe retry can proceed.
func AcquireRelayIdempotency(userID int, key, fingerprint string) error {
	if !WalletLedgerIsolationEnabled() || key == "" || fingerprint == "" || userID <= 0 {
		return nil
	}
	return DB.Transaction(func(tx *gorm.DB) error {
		candidate := &RelayIdempotencyReceipt{UserID: userID, Key: key, Fingerprint: fingerprint}
		created := tx.Clauses(clause.OnConflict{Columns: []clause.Column{{Name: "user_id"}, {Name: "key"}}, DoNothing: true}).Create(candidate)
		if created.Error != nil {
			return created.Error
		}
		if created.RowsAffected == 1 {
			return nil
		}
		var existing RelayIdempotencyReceipt
		if err := tx.Where("user_id = ? AND key = ?", userID, key).First(&existing).Error; err != nil {
			return err
		}
		if existing.Fingerprint != fingerprint {
			return ErrRelayIdempotencyConflict
		}
		return ErrRelayIdempotencyDuplicate
	})
}

func CompleteRelayIdempotency(userID int, key string) error {
	if !WalletLedgerIsolationEnabled() || key == "" || userID <= 0 {
		return nil
	}
	return DB.Model(&RelayIdempotencyReceipt{}).Where("user_id = ? AND key = ?", userID, key).Update("completed", true).Error
}

func ReleaseRelayIdempotency(userID int, key string) error {
	if !WalletLedgerIsolationEnabled() || key == "" || userID <= 0 {
		return nil
	}
	return DB.Where("user_id = ? AND key = ?", userID, key).Delete(&RelayIdempotencyReceipt{}).Error
}
