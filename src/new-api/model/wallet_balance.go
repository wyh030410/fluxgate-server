package model

import (
	"errors"

	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

const (
	WalletSourcePlatformRecharge = "platform_recharge"
	WalletSourceRechargeBonus    = "recharge_bonus"
	WalletSourcePlatformGrant    = "platform_grant"
	WalletSourceUnknownLegacy    = "unknown_legacy"
)

var (
	ErrWalletSourceInvalid    = errors.New("invalid wallet source")
	ErrWalletCreditCredential = errors.New("wallet credit credential is required")
)

// WalletBalance keeps the provenance buckets for a user's wallet.  The
// aggregate users.quota remains the existing authorization balance; these
// columns are deliberately additive and do not rewrite historical balances.
type WalletBalance struct {
	UserID                int `gorm:"primaryKey"`
	PlatformRechargeQuota int
	RechargeBonusQuota    int
	PlatformGrantQuota    int
	UnknownLegacyQuota    int
}

// WalletCreditReceipt is an immutable, idempotency credential for a known
// wallet credit.  Credential is globally unique because payment providers and
// administrator tools must not credit the same event twice.
type WalletCreditReceipt struct {
	ID         int    `gorm:"primaryKey"`
	UserID     int    `gorm:"index;not null"`
	Source     string `gorm:"type:varchar(32);not null"`
	Quota      int    `gorm:"not null"`
	Credential string `gorm:"type:varchar(255);uniqueIndex;not null"`
	OperatorID int
	CreatedAt  int64 `gorm:"autoCreateTime"`
}

func walletSourceKnown(source string) bool {
	return source == WalletSourcePlatformRecharge || source == WalletSourceRechargeBonus || source == WalletSourcePlatformGrant
}

// MigrateLegacyWalletBalances adds a provenance snapshot for every user that
// has none.  It is safe to repeat: it only inserts missing rows, preserves the
// exact aggregate quota (including debt), and never updates users.quota.
func MigrateLegacyWalletBalances(db *gorm.DB) error {
	if db == nil {
		return errors.New("wallet balance migration database is nil")
	}
	return db.Transaction(func(tx *gorm.DB) error {
		var users []User
		if err := tx.Select("id", "quota").Find(&users).Error; err != nil {
			return err
		}
		for _, user := range users {
			balance := WalletBalance{UserID: user.Id, UnknownLegacyQuota: user.Quota}
			if err := tx.Where("user_id = ?", user.Id).FirstOrCreate(&balance).Error; err != nil {
				return err
			}
		}
		return nil
	})
}

func ensureWalletBalance(tx *gorm.DB, userID int) (*WalletBalance, error) {
	var user User
	if err := lockForUpdate(tx).Select("id", "quota").First(&user, userID).Error; err != nil {
		return nil, err
	}
	balance := &WalletBalance{}
	if err := lockForUpdate(tx).Where("user_id = ?", userID).First(balance).Error; err == nil {
		return balance, nil
	} else if !errors.Is(err, gorm.ErrRecordNotFound) {
		return nil, err
	}
	balance = &WalletBalance{UserID: userID, UnknownLegacyQuota: user.Quota}
	if err := tx.Create(balance).Error; err != nil {
		return nil, err
	}
	return balance, nil
}

// CreditWalletSource atomically credits a known source, the aggregate wallet,
// and its immutable credential.  It is intentionally not called for legacy
// balances, whose origin cannot be inferred from reliable evidence.
func CreditWalletSource(tx *gorm.DB, userID int, source string, quota int, credential string, operatorID int) error {
	if !walletSourceKnown(source) || quota <= 0 {
		return ErrWalletSourceInvalid
	}
	if credential == "" {
		return ErrWalletCreditCredential
	}
	balance, err := ensureWalletBalance(tx, userID)
	if err != nil {
		return err
	}
	receipt := &WalletCreditReceipt{UserID: userID, Source: source, Quota: quota, Credential: credential, OperatorID: operatorID}
	created := tx.Clauses(clause.OnConflict{Columns: []clause.Column{{Name: "credential"}}, DoNothing: true}).Create(receipt)
	if created.Error != nil {
		return created.Error
	}
	if created.RowsAffected == 0 {
		var existing WalletCreditReceipt
		if err := tx.Where("credential = ?", credential).First(&existing).Error; err != nil {
			return err
		}
		if existing.UserID != userID || existing.Source != source || existing.Quota != quota || existing.OperatorID != operatorID {
			return ErrWalletSourceInvalid
		}
		return nil
	}
	if err := creditTopUpQuota(tx, userID, quota, nil); err != nil {
		return err
	}
	switch source {
	case WalletSourcePlatformRecharge:
		balance.PlatformRechargeQuota += quota
	case WalletSourceRechargeBonus:
		balance.RechargeBonusQuota += quota
	case WalletSourcePlatformGrant:
		balance.PlatformGrantQuota += quota
	}
	return tx.Save(balance).Error
}
