package model

import (
	"errors"
	"fmt"
	"strings"

	"github.com/QuantumNous/new-api/common"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

// WalletSettlementReceipt makes an authenticated request settlement durable
// and idempotent across process restarts.
type WalletSettlementReceipt struct {
	Id        int    `gorm:"primaryKey"`
	UserId    int    `gorm:"uniqueIndex:idx_wallet_settlement_request,priority:1"`
	RequestId string `gorm:"type:varchar(191);uniqueIndex:idx_wallet_settlement_request,priority:2"`
	Charged   int    `gorm:"not null"`
	CreatedAt int64  `gorm:"bigint"`
}

var walletSettlementBeforeCommit func() error

// SettleWalletRequest atomically debits the authenticated user's available
// balance and writes its receipt. A matching retry returns the original
// receipt; a different amount for the same request is rejected.
func SettleWalletRequest(userID int, requestID string, charged int) (*WalletSettlementReceipt, error) {
	if userID <= 0 || strings.TrimSpace(requestID) == "" || charged <= 0 {
		return nil, errors.New("invalid wallet settlement")
	}
	var receipt WalletSettlementReceipt
	err := DB.Transaction(func(tx *gorm.DB) error {
		var existing WalletSettlementReceipt
		result := tx.Where("user_id = ? AND request_id = ?", userID, requestID).First(&existing)
		if result.Error == nil {
			if existing.Charged != charged {
				return fmt.Errorf("wallet settlement request conflict")
			}
			receipt = existing
			return nil
		}
		if !errors.Is(result.Error, gorm.ErrRecordNotFound) {
			return result.Error
		}
		var user User
		if err := lockForUpdate(tx).Where("id = ?", userID).First(&user).Error; err != nil {
			return err
		}
		if user.Quota < charged {
			return errors.New("wallet quota insufficient")
		}
		row := WalletSettlementReceipt{UserId: userID, RequestId: requestID, Charged: charged, CreatedAt: common.GetTimestamp()}
		created := tx.Clauses(clause.OnConflict{Columns: []clause.Column{{Name: "user_id"}, {Name: "request_id"}}, DoNothing: true}).Create(&row)
		if created.Error != nil {
			return created.Error
		}
		if created.RowsAffected == 0 {
			if err := tx.Where("user_id = ? AND request_id = ?", userID, requestID).First(&receipt).Error; err != nil {
				return err
			}
			if receipt.Charged != charged {
				return fmt.Errorf("wallet settlement request conflict")
			}
			return nil
		}
		if err := tx.Model(&User{}).Where("id = ? AND quota >= ?", userID, charged).Update("quota", gorm.Expr("quota - ?", charged)).Error; err != nil {
			return err
		}
		if walletSettlementBeforeCommit != nil {
			if err := walletSettlementBeforeCommit(); err != nil {
				return err
			}
		}
		receipt = row
		return nil
	})
	if err != nil {
		return nil, err
	}
	return &receipt, nil
}
