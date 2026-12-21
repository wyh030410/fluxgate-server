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
	Id                  int    `gorm:"primaryKey"`
	UserId              int    `gorm:"uniqueIndex:idx_wallet_settlement_request,priority:1"`
	RequestId           string `gorm:"type:varchar(191);uniqueIndex:idx_wallet_settlement_request,priority:2"`
	Charged             int    `gorm:"not null"`
	Due                 int    `gorm:"not null;default:0"`
	SubscriptionCharged int64  `gorm:"not null;default:0"`
	WalletCharged       int    `gorm:"not null;default:0"`
	Outstanding         int    `gorm:"not null;default:0"`
	WalletAuthorized    bool   `gorm:"not null"`
	SubscriptionId      int    `gorm:"index"`
	CreatedAt           int64  `gorm:"bigint"`
}

type SubscriptionWalletSettlementParams struct {
	UserID           int
	RequestID        string
	SubscriptionID   int
	Due              int
	WalletAuthorized bool
}

func SettleSubscriptionWalletRequest(p SubscriptionWalletSettlementParams) (*WalletSettlementReceipt, error) {
	if p.UserID <= 0 || p.SubscriptionID <= 0 || p.Due <= 0 || strings.TrimSpace(p.RequestID) == "" {
		return nil, errors.New("invalid subscription settlement")
	}
	var out WalletSettlementReceipt
	err := DB.Transaction(func(tx *gorm.DB) error {
		var old WalletSettlementReceipt
		if err := tx.Where("user_id = ? AND request_id = ?", p.UserID, p.RequestID).First(&old).Error; err == nil {
			if old.Due != p.Due || old.SubscriptionId != p.SubscriptionID || old.WalletAuthorized != p.WalletAuthorized {
				return errors.New("wallet settlement request conflict")
			}
			out = old
			return nil
		} else if !errors.Is(err, gorm.ErrRecordNotFound) {
			return err
		}
		var sub UserSubscription
		if err := lockForUpdate(tx).Where("id = ? AND user_id = ?", p.SubscriptionID, p.UserID).First(&sub).Error; err != nil {
			return err
		}
		var user User
		if err := lockForUpdate(tx).Where("id = ?", p.UserID).First(&user).Error; err != nil {
			return err
		}
		remain := sub.AmountTotal - sub.AmountUsed
		if sub.AmountTotal <= 0 {
			remain = int64(p.Due)
		}
		subCharge := min(int64(p.Due), max(int64(0), remain))
		due := p.Due - int(subCharge)
		wallet := 0
		if p.WalletAuthorized {
			wallet = min(due, max(0, user.Quota))
		}
		row := WalletSettlementReceipt{UserId: p.UserID, RequestId: p.RequestID, Charged: int(subCharge) + wallet, Due: p.Due, SubscriptionCharged: subCharge, WalletCharged: wallet, Outstanding: due - wallet, WalletAuthorized: p.WalletAuthorized, SubscriptionId: p.SubscriptionID, CreatedAt: common.GetTimestamp()}
		if err := tx.Create(&row).Error; err != nil {
			return err
		}
		if subCharge > 0 {
			if err := tx.Model(&sub).Update("amount_used", gorm.Expr("amount_used + ?", subCharge)).Error; err != nil {
				return err
			}
		}
		if wallet > 0 {
			if err := tx.Model(&user).Update("quota", gorm.Expr("quota - ?", wallet)).Error; err != nil {
				return err
			}
		}
		if walletSettlementBeforeCommit != nil {
			if err := walletSettlementBeforeCommit(); err != nil {
				return err
			}
		}
		out = row
		return nil
	})
	if err != nil {
		return nil, err
	}
	return &out, nil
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
