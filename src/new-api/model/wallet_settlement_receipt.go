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
	SubscriptionPrepaid int64  `gorm:"not null;default:0"`
	WalletCharged       int    `gorm:"not null;default:0"`
	Outstanding         int    `gorm:"not null;default:0"`
	WalletAuthorized    bool   `gorm:"not null"`
	SubscriptionId      int    `gorm:"index"`
	CreatedAt           int64  `gorm:"bigint"`
}

type SubscriptionWalletSettlementParams struct {
	UserID         int
	RequestID      string
	SubscriptionID int
	Due            int
	// SubscriptionPrepaid is a charge already reserved for this logical
	// request. It is reported in the receipt but never applied a second time.
	SubscriptionPrepaid int64
	WalletAuthorized    bool
}

func SettleSubscriptionWalletRequest(p SubscriptionWalletSettlementParams) (*WalletSettlementReceipt, error) {
	if p.UserID <= 0 || p.SubscriptionID <= 0 || p.Due < 0 || p.SubscriptionPrepaid < 0 || strings.TrimSpace(p.RequestID) == "" {
		return nil, errors.New("invalid subscription settlement")
	}
	var out WalletSettlementReceipt
	readCommittedReceipt := false
	err := DB.Transaction(func(tx *gorm.DB) error {
		var old WalletSettlementReceipt
		if err := tx.Where("user_id = ? AND request_id = ?", p.UserID, p.RequestID).First(&old).Error; err == nil {
			if old.Due != p.Due || old.SubscriptionId != p.SubscriptionID || old.WalletAuthorized != p.WalletAuthorized || old.SubscriptionPrepaid != p.SubscriptionPrepaid {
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
		// The reservation is already reflected in AmountUsed.  For an
		// over-reservation, settle the refund here with the durable receipt,
		// rather than delegating a second non-atomic refund to the caller.
		additionalSubCharge := int64(0)
		subCharge := p.SubscriptionPrepaid
		if p.SubscriptionPrepaid > int64(p.Due) {
			subCharge = int64(p.Due)
			additionalSubCharge = subCharge - p.SubscriptionPrepaid
		} else {
			additionalSubCharge = min(int64(p.Due)-p.SubscriptionPrepaid, max(int64(0), remain))
			subCharge = p.SubscriptionPrepaid + additionalSubCharge
		}
		due := p.Due - int(subCharge)
		wallet := 0
		if p.WalletAuthorized {
			wallet = min(due, max(0, user.Quota))
		}
		row := WalletSettlementReceipt{UserId: p.UserID, RequestId: p.RequestID, Charged: int(subCharge) + wallet, Due: p.Due, SubscriptionCharged: subCharge, SubscriptionPrepaid: p.SubscriptionPrepaid, WalletCharged: wallet, Outstanding: due - wallet, WalletAuthorized: p.WalletAuthorized, SubscriptionId: p.SubscriptionID, CreatedAt: common.GetTimestamp()}
		created := tx.Clauses(clause.OnConflict{Columns: []clause.Column{{Name: "user_id"}, {Name: "request_id"}}, DoNothing: true}).Create(&row)
		if created.Error != nil {
			return created.Error
		}
		if created.RowsAffected == 0 {
			// MySQL's repeatable-read transaction may not see the row that won
			// this unique-key race. Commit this no-op transaction and read it in
			// a fresh snapshot below; the conflicting INSERT already waited for
			// the winning transaction to decide commit versus rollback.
			readCommittedReceipt = true
			return nil
		}
		if additionalSubCharge != 0 {
			if err := tx.Model(&sub).Update("amount_used", gorm.Expr("amount_used + ?", additionalSubCharge)).Error; err != nil {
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
	if readCommittedReceipt {
		if err := DB.Where("user_id = ? AND request_id = ?", p.UserID, p.RequestID).First(&out).Error; err != nil {
			return nil, err
		}
		if out.Due != p.Due || out.SubscriptionId != p.SubscriptionID || out.WalletAuthorized != p.WalletAuthorized || out.SubscriptionPrepaid != p.SubscriptionPrepaid {
			return nil, errors.New("wallet settlement request conflict")
		}
	}
	return &out, nil
}

var walletSettlementBeforeCommit func() error

// SetWalletSettlementBeforeCommitForTest installs the transaction-boundary
// failure hook used by integration tests.  It is deliberately a no-op unless
// a test supplies a hook; production callers never configure it.
func SetWalletSettlementBeforeCommitForTest(hook func() error) {
	walletSettlementBeforeCommit = hook
}

// SettleWalletRequest atomically debits the authenticated user's available
// balance and writes its receipt.  A wallet undercharge may be larger than the
// remaining balance: the receipt records the amount actually paid and the
// confirmed outstanding amount, rather than turning a completed relay into a
// false successful full charge or creating wallet debt.  A matching retry
// returns the original receipt; a different amount for the same request is
// rejected.
func SettleWalletRequest(userID int, requestID string, charged int) (*WalletSettlementReceipt, error) {
	if userID <= 0 || strings.TrimSpace(requestID) == "" || charged <= 0 {
		return nil, errors.New("invalid wallet settlement")
	}
	var receipt WalletSettlementReceipt
	readCommittedReceipt := false
	err := DB.Transaction(func(tx *gorm.DB) error {
		var existing WalletSettlementReceipt
		result := tx.Where("user_id = ? AND request_id = ?", userID, requestID).First(&existing)
		if result.Error == nil {
			existingDue := existing.Due
			if existingDue == 0 { // rows written before Due was introduced
				existingDue = existing.Charged
			}
			if existingDue != charged {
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
		paid := min(charged, max(0, user.Quota))
		row := WalletSettlementReceipt{UserId: userID, RequestId: requestID, Charged: paid, Due: charged, WalletCharged: paid, Outstanding: charged - paid, CreatedAt: common.GetTimestamp()}
		created := tx.Clauses(clause.OnConflict{Columns: []clause.Column{{Name: "user_id"}, {Name: "request_id"}}, DoNothing: true}).Create(&row)
		if created.Error != nil {
			return created.Error
		}
		if created.RowsAffected == 0 {
			readCommittedReceipt = true
			return nil
		}
		if paid > 0 {
			if err := tx.Model(&User{}).Where("id = ? AND quota >= ?", userID, paid).Update("quota", gorm.Expr("quota - ?", paid)).Error; err != nil {
				return err
			}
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
	if readCommittedReceipt {
		if err := DB.Where("user_id = ? AND request_id = ?", userID, requestID).First(&receipt).Error; err != nil {
			return nil, err
		}
		receiptDue := receipt.Due
		if receiptDue == 0 {
			receiptDue = receipt.Charged
		}
		if receiptDue != charged {
			return nil, fmt.Errorf("wallet settlement request conflict")
		}
	}
	return &receipt, nil
}
