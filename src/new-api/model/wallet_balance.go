package model

import (
	"errors"
	"fmt"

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

// WalletLedgerIsolationMode is deliberately a per-database opt-in.  Startup
// never creates it; only an operator/test that explicitly calls
// EnableWalletLedgerIsolation can make normal business writes mirror into the
// provenance tables.
type WalletLedgerIsolationMode struct {
	ID      int `gorm:"primaryKey"`
	Enabled bool
}

// WalletBusinessReceipt is the server-side audit and idempotency receipt for
// explicit-isolation business writes.  The client key is scoped by operator
// and operation and is never used as the provenance credential itself.
type WalletBusinessReceipt struct {
	ID               int    `gorm:"primaryKey"`
	OperatorID       int    `gorm:"uniqueIndex:idx_wallet_business_key,priority:1"`
	Operation        string `gorm:"type:varchar(32);uniqueIndex:idx_wallet_business_key,priority:2"`
	IdempotencyKey   string `gorm:"type:varchar(191);uniqueIndex:idx_wallet_business_key,priority:3"`
	UserID           int    `gorm:"index;not null"`
	Quota            int    `gorm:"not null"`
	BeforeQuota      int    `gorm:"not null"`
	AfterQuota       int    `gorm:"not null"`
	Reason           string `gorm:"type:varchar(255)"`
	SourceCredential string `gorm:"type:varchar(255);uniqueIndex"`
	CreatedAt        int64  `gorm:"autoCreateTime"`
}

// RelayIdempotencyReceipt is an isolation-only admission record for relay
// requests.  It is intentionally separate from financial receipts: it is
// acquired before selecting a channel, so duplicate delivery cannot create a
// second upstream call, log, statistic, or pre-consume reservation.
type RelayIdempotencyReceipt struct {
	ID          int    `gorm:"primaryKey"`
	UserID      int    `gorm:"uniqueIndex:idx_relay_idempotency_key,priority:1"`
	Key         string `gorm:"type:varchar(191);uniqueIndex:idx_relay_idempotency_key,priority:2"`
	Fingerprint string `gorm:"type:char(64);not null"`
	Completed   bool   `gorm:"not null;default:false"`
	CreatedAt   int64  `gorm:"autoCreateTime"`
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

// WalletDebitReceipt makes a known-source consumption event idempotent.  It
// intentionally has no representation for unknown_legacy: policy for spending
// unproven balances remains an explicit product decision.
type WalletDebitReceipt struct {
	ID                    int    `gorm:"primaryKey"`
	UserID                int    `gorm:"index;not null"`
	EventID               string `gorm:"type:varchar(255);uniqueIndex;not null"`
	Quota                 int    `gorm:"not null"`
	PlatformRechargeQuota int    `gorm:"not null"`
	RechargeBonusQuota    int    `gorm:"not null"`
	PlatformGrantQuota    int    `gorm:"not null"`
	CreatedAt             int64  `gorm:"autoCreateTime"`
}

// WalletDebitRefundReceipt records the exact bucket allocation restored for a
// debit event.  The refund key is a stable billing stage key, so a redelivery
// cannot credit a wallet twice.
type WalletDebitRefundReceipt struct {
	ID                    int    `gorm:"primaryKey"`
	DebitEventID          string `gorm:"type:varchar(255);index;not null"`
	RefundEventID         string `gorm:"type:varchar(255);uniqueIndex;not null"`
	UserID                int    `gorm:"index;not null"`
	Quota                 int    `gorm:"not null"`
	PlatformRechargeQuota int    `gorm:"not null"`
	RechargeBonusQuota    int    `gorm:"not null"`
	PlatformGrantQuota    int    `gorm:"not null"`
	CreatedAt             int64  `gorm:"autoCreateTime"`
}

// WalletBalanceMigrationBatch and WalletBalanceMigrationEvidence are an
// operator-invoked, isolated reconstruction ledger.  They are deliberately
// not registered in startup migration: importing historical provenance must
// be reviewed and run against an explicitly selected database.
type WalletBalanceMigrationBatch struct {
	BatchID   string `gorm:"primaryKey;type:varchar(128)"`
	CreatedAt int64  `gorm:"autoCreateTime"`
}

type WalletBalanceMigrationEvidence struct {
	ID         int    `gorm:"primaryKey"`
	BatchID    string `gorm:"type:varchar(128);not null;uniqueIndex:idx_wallet_migration_event,priority:1"`
	EventID    string `gorm:"type:varchar(255);not null;uniqueIndex:idx_wallet_migration_event,priority:2"`
	UserID     int    `gorm:"index;not null"`
	Source     string `gorm:"type:varchar(32);not null"`
	Direction  string `gorm:"type:varchar(16);not null"`
	Quota      int    `gorm:"not null"`
	Credential string `gorm:"type:varchar(255);not null"`
	OccurredAt int64  `gorm:"not null"`
}

const (
	WalletEvidenceCredit = "credit"
	WalletEvidenceDebit  = "debit"
)

// LegacyWalletEvidence is supplied by an operator from a complete,
// independently auditable history.  A credit needs its original credential;
// a debit needs the source it consumed.  The migration refuses to guess either.
type LegacyWalletEvidence struct {
	EventID    string
	UserID     int
	Source     string
	Direction  string
	Quota      int
	Credential string
	OccurredAt int64
}

// WalletLedgerIsolation is an explicit opt-in adapter for migration and
// verification environments.  It never changes the process-wide DB or startup
// schema, so production remains on its existing wallet behavior until a later
// product decision explicitly wires it in.
type WalletLedgerIsolation struct {
	DB *gorm.DB
}

// PrepareWalletLedgerIsolation creates only the tables required by an
// explicitly selected isolated database.  Callers must not use this at
// application startup or against a production connection.
func PrepareWalletLedgerIsolation(db *gorm.DB) error {
	if db == nil {
		return errors.New("wallet ledger database is nil")
	}
	return db.AutoMigrate(&WalletBalance{}, &WalletCreditReceipt{}, &WalletDebitReceipt{}, &WalletDebitRefundReceipt{}, &WalletBalanceMigrationBatch{}, &WalletBalanceMigrationEvidence{}, &WalletLedgerIsolationMode{}, &WalletBusinessReceipt{}, &RelayIdempotencyReceipt{})
}

// EnableWalletLedgerIsolation is intentionally explicit and intended only for
// an isolated database prepared by PrepareWalletLedgerIsolation.
func EnableWalletLedgerIsolation(db *gorm.DB) error {
	if db == nil {
		return errors.New("wallet ledger database is nil")
	}
	return db.Transaction(func(tx *gorm.DB) error {
		return tx.Save(&WalletLedgerIsolationMode{ID: 1, Enabled: true}).Error
	})
}

func walletLedgerIsolationEnabled(tx *gorm.DB) bool {
	if tx == nil || !tx.Migrator().HasTable(&WalletLedgerIsolationMode{}) {
		return false
	}
	var mode WalletLedgerIsolationMode
	return tx.Where("id = ? AND enabled = ?", 1, true).First(&mode).Error == nil
}

func WalletLedgerIsolationEnabled() bool { return walletLedgerIsolationEnabled(DB) }

// ConsumeKnownWalletSourcesForRequest is the normal relay-facing isolated
// debit.  The request ID, not the usage amount, makes a retry idempotent.
func ConsumeKnownWalletSourcesForRequest(userID, quota int, requestID string) error {
	if !WalletLedgerIsolationEnabled() {
		return errors.New("wallet ledger isolation is not enabled")
	}
	if requestID == "" {
		return ErrWalletSourceInvalid
	}
	return DB.Transaction(func(tx *gorm.DB) error {
		return DebitKnownWalletSources(tx, userID, quota, "consume:"+requestID)
	})
}

// RecordIsolatedWalletInitial mirrors a newly created user's already-written
// initial quota.  It does not change users.quota, so it cannot double-credit.
func RecordIsolatedWalletInitial(tx *gorm.DB, userID, quota int, credential string) error {
	if !walletLedgerIsolationEnabled(tx) {
		return nil
	}
	// Registration writes users.quota before this mirror is called.  Unlike an
	// old account, that value is entirely explained by the registration and
	// invitation credits below; using ensureWalletBalance here would snapshot it
	// as unknown_legacy and then add the same units to platform_grant again.
	balance := &WalletBalance{UserID: userID}
	err := tx.Where("user_id = ?", userID).First(balance).Error
	if errors.Is(err, gorm.ErrRecordNotFound) {
		if err := tx.Create(balance).Error; err != nil {
			return err
		}
	} else if err != nil {
		return err
	}
	if quota <= 0 {
		return tx.Save(balance).Error
	}
	return recordWalletCredit(tx, balance, userID, WalletSourcePlatformGrant, quota, credential, 0)
}

// RecordIsolatedWalletCredit mirrors a credit already applied by a normal
// business transaction.  The credential makes retries harmless.
func RecordIsolatedWalletCredit(tx *gorm.DB, userID int, source string, quota int, credential string, operatorID int) error {
	if !walletLedgerIsolationEnabled(tx) {
		return nil
	}
	balance, err := ensureWalletBalance(tx, userID)
	if err != nil {
		return err
	}
	return recordWalletCredit(tx, balance, userID, source, quota, credential, operatorID)
}

func (ledger WalletLedgerIsolation) Credit(userID int, source string, quota int, credential string, operatorID int) error {
	if ledger.DB == nil {
		return errors.New("wallet ledger database is nil")
	}
	return ledger.DB.Transaction(func(tx *gorm.DB) error {
		return CreditWalletSource(tx, userID, source, quota, credential, operatorID)
	})
}

func (ledger WalletLedgerIsolation) ConsumeKnown(userID int, quota int, eventID string) error {
	if ledger.DB == nil {
		return errors.New("wallet ledger database is nil")
	}
	return ledger.DB.Transaction(func(tx *gorm.DB) error {
		return DebitKnownWalletSources(tx, userID, quota, eventID)
	})
}

func walletSourceKnown(source string) bool {
	return source == WalletSourcePlatformRecharge || source == WalletSourceRechargeBonus || source == WalletSourcePlatformGrant
}

func walletBalanceForSource(balance *WalletBalance, source string) *int {
	switch source {
	case WalletSourcePlatformRecharge:
		return &balance.PlatformRechargeQuota
	case WalletSourceRechargeBonus:
		return &balance.RechargeBonusQuota
	case WalletSourcePlatformGrant:
		return &balance.PlatformGrantQuota
	default:
		return nil
	}
}

// RebuildLegacyWalletBalances reconstructs only balances whose complete,
// ordered evidence proves every remaining unit.  Any missing, conflicting or
// non-conserving history is retained as unknown_legacy instead of inferred.
// Repeating a batch is idempotent because event IDs are unique per batch.
func RebuildLegacyWalletBalances(db *gorm.DB, batchID string, evidence []LegacyWalletEvidence) error {
	if db == nil || batchID == "" {
		return errors.New("wallet balance migration batch is required")
	}
	return db.Transaction(func(tx *gorm.DB) error {
		// A completed batch is immutable.  Rebuilding it after normal business
		// credits or debits have committed would otherwise replace the live
		// source buckets with the old migration snapshot.  We still validate the
		// supplied event set below, but a matching retry is a no-op.
		var batch WalletBalanceMigrationBatch
		existingBatch := false
		err := tx.Where("batch_id = ?", batchID).First(&batch).Error
		if err == nil {
			existingBatch = true
		} else if errors.Is(err, gorm.ErrRecordNotFound) {
			if err := tx.Create(&WalletBalanceMigrationBatch{BatchID: batchID}).Error; err != nil {
				return err
			}
		} else {
			return err
		}
		for _, event := range evidence {
			if event.EventID == "" || event.UserID <= 0 || !walletSourceKnown(event.Source) || (event.Direction != WalletEvidenceCredit && event.Direction != WalletEvidenceDebit) || event.Quota <= 0 || event.Credential == "" {
				return fmt.Errorf("invalid wallet migration evidence %q", event.EventID)
			}
			row := WalletBalanceMigrationEvidence{BatchID: batchID, EventID: event.EventID, UserID: event.UserID, Source: event.Source, Direction: event.Direction, Quota: event.Quota, Credential: event.Credential, OccurredAt: event.OccurredAt}
			created := tx.Clauses(clause.OnConflict{Columns: []clause.Column{{Name: "batch_id"}, {Name: "event_id"}}, DoNothing: true}).Create(&row)
			if created.Error != nil {
				return created.Error
			}
			if created.RowsAffected == 0 {
				var stored WalletBalanceMigrationEvidence
				if err := tx.Where("batch_id = ? AND event_id = ?", batchID, event.EventID).First(&stored).Error; err != nil {
					return err
				}
				if stored.UserID != event.UserID || stored.Source != event.Source || stored.Direction != event.Direction || stored.Quota != event.Quota || stored.Credential != event.Credential || stored.OccurredAt != event.OccurredAt {
					return fmt.Errorf("conflicting wallet migration evidence %q", event.EventID)
				}
			}
		}
		if existingBatch {
			return nil
		}

		var users []User
		// The reconstruction writes source buckets derived from users.quota.  Lock
		// the same user rows that normal credits/debits lock before taking that
		// snapshot, otherwise a new batch can overwrite a concurrently committed
		// online source update with stale evidence.
		if err := lockForUpdate(tx).Select("id", "quota").Find(&users).Error; err != nil {
			return err
		}
		var rows []WalletBalanceMigrationEvidence
		if err := tx.Where("batch_id = ?", batchID).Order("user_id, occurred_at, id").Find(&rows).Error; err != nil {
			return err
		}
		byUser := make(map[int][]WalletBalanceMigrationEvidence)
		for _, row := range rows {
			byUser[row.UserID] = append(byUser[row.UserID], row)
		}
		for _, user := range users {
			// A later migration batch is evidence processing, not an authority to
			// replace buckets that normal isolated business writes already own.
			// This also covers a bucket that was spent back to zero: its immutable
			// credit/debit receipt still proves that the live ledger has progressed
			// beyond the historical snapshot.
			var live WalletBalance
			liveErr := lockForUpdate(tx).Where("user_id = ?", user.Id).First(&live).Error
			if liveErr == nil {
				var receiptCount int64
				if err := tx.Model(&WalletCreditReceipt{}).Where("user_id = ?", user.Id).Count(&receiptCount).Error; err != nil {
					return err
				}
				if receiptCount == 0 {
					if err := tx.Model(&WalletDebitReceipt{}).Where("user_id = ?", user.Id).Count(&receiptCount).Error; err != nil {
						return err
					}
				}
				if receiptCount > 0 || live.PlatformRechargeQuota != 0 || live.RechargeBonusQuota != 0 || live.PlatformGrantQuota != 0 {
					continue
				}
			} else if !errors.Is(liveErr, gorm.ErrRecordNotFound) {
				return liveErr
			}
			candidate := WalletBalance{UserID: user.Id, UnknownLegacyQuota: user.Quota}
			known := user.Quota >= 0 && len(byUser[user.Id]) > 0
			for _, row := range byUser[user.Id] {
				bucket := walletBalanceForSource(&candidate, row.Source)
				if bucket == nil {
					known = false
					break
				}
				if row.Direction == WalletEvidenceCredit {
					*bucket += row.Quota
				} else if *bucket >= row.Quota {
					*bucket -= row.Quota
				} else {
					known = false
					break
				}
			}
			if known && candidate.PlatformRechargeQuota+candidate.RechargeBonusQuota+candidate.PlatformGrantQuota == user.Quota {
				candidate.UnknownLegacyQuota = 0
			} else {
				candidate.PlatformRechargeQuota, candidate.RechargeBonusQuota, candidate.PlatformGrantQuota = 0, 0, 0
			}
			if err := tx.Save(&candidate).Error; err != nil {
				return err
			}
		}
		return nil
	})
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
	// This public adapter owns the aggregate credit as well as the provenance
	// receipt.  Insert the receipt first so a retry cannot add quota twice.
	if !walletSourceKnown(source) || quota <= 0 || credential == "" {
		if credential == "" {
			return ErrWalletCreditCredential
		}
		return ErrWalletSourceInvalid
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

func recordWalletCredit(tx *gorm.DB, balance *WalletBalance, userID int, source string, quota int, credential string, operatorID int) error {
	if !walletSourceKnown(source) || quota <= 0 {
		return ErrWalletSourceInvalid
	}
	if credential == "" {
		return ErrWalletCreditCredential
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

// DebitKnownWalletSources consumes only proved buckets in the documented
// order: platform recharge, recharge bonus, then platform grant.  The user
// aggregate, buckets and receipt are written in one transaction supplied by
// the caller; unknown legacy quota is never spent or used as collateral.
func DebitKnownWalletSources(tx *gorm.DB, userID int, quota int, eventID string) error {
	if tx == nil || userID <= 0 || quota <= 0 || eventID == "" {
		return ErrWalletSourceInvalid
	}
	var existing WalletDebitReceipt
	if err := tx.Where("event_id = ?", eventID).First(&existing).Error; err == nil {
		if existing.UserID == userID && existing.Quota == quota {
			return nil
		}
		return ErrWalletSourceInvalid
	} else if !errors.Is(err, gorm.ErrRecordNotFound) {
		return err
	}
	balance, err := ensureWalletBalance(tx, userID)
	if err != nil {
		return err
	}
	if balance.PlatformRechargeQuota+balance.RechargeBonusQuota+balance.PlatformGrantQuota < quota {
		return ErrWalletSourceInvalid
	}
	remaining := quota
	take := func(bucket *int) int {
		amount := min(*bucket, remaining)
		*bucket -= amount
		remaining -= amount
		return amount
	}
	platformRecharge := take(&balance.PlatformRechargeQuota)
	rechargeBonus := take(&balance.RechargeBonusQuota)
	platformGrant := take(&balance.PlatformGrantQuota)
	if remaining != 0 {
		return ErrWalletSourceInvalid
	}
	result := tx.Model(&User{}).Where("id = ? AND quota >= ?", userID, quota).Update("quota", gorm.Expr("quota - ?", quota))
	if result.Error != nil {
		return result.Error
	}
	if result.RowsAffected != 1 {
		return gorm.ErrRecordNotFound
	}
	if err := tx.Save(balance).Error; err != nil {
		return err
	}
	return tx.Create(&WalletDebitReceipt{UserID: userID, EventID: eventID, Quota: quota, PlatformRechargeQuota: platformRecharge, RechargeBonusQuota: rechargeBonus, PlatformGrantQuota: platformGrant}).Error
}

// RefundKnownWalletDebit restores a previously committed known-source debit.
// Its stable refund event key makes a retry harmless and preserves the exact
// source allocation recorded by the debit receipt.
func RefundKnownWalletDebit(tx *gorm.DB, debitEventID, refundEventID string) error {
	if tx == nil || debitEventID == "" || refundEventID == "" {
		return ErrWalletSourceInvalid
	}
	var existing WalletDebitRefundReceipt
	if err := tx.Where("refund_event_id = ?", refundEventID).First(&existing).Error; err == nil {
		if existing.DebitEventID == debitEventID {
			return nil
		}
		return ErrWalletSourceInvalid
	} else if !errors.Is(err, gorm.ErrRecordNotFound) {
		return err
	}
	var debit WalletDebitReceipt
	if err := tx.Where("event_id = ?", debitEventID).First(&debit).Error; err != nil {
		return err
	}
	var refunded int64
	if err := tx.Model(&WalletDebitRefundReceipt{}).Where("debit_event_id = ?", debitEventID).Select("COALESCE(SUM(quota), 0)").Scan(&refunded).Error; err != nil {
		return err
	}
	if refunded != 0 {
		// A billing reserve is refunded as a single stage.  Refusing a second,
		// differently keyed refund is safer than guessing a partial allocation.
		return ErrWalletSourceInvalid
	}
	balance, err := ensureWalletBalance(tx, debit.UserID)
	if err != nil {
		return err
	}
	balance.PlatformRechargeQuota += debit.PlatformRechargeQuota
	balance.RechargeBonusQuota += debit.RechargeBonusQuota
	balance.PlatformGrantQuota += debit.PlatformGrantQuota
	if err := tx.Model(&User{}).Where("id = ?", debit.UserID).Update("quota", gorm.Expr("quota + ?", debit.Quota)).Error; err != nil {
		return err
	}
	if err := tx.Save(balance).Error; err != nil {
		return err
	}
	return tx.Create(&WalletDebitRefundReceipt{DebitEventID: debitEventID, RefundEventID: refundEventID, UserID: debit.UserID, Quota: debit.Quota, PlatformRechargeQuota: debit.PlatformRechargeQuota, RechargeBonusQuota: debit.RechargeBonusQuota, PlatformGrantQuota: debit.PlatformGrantQuota}).Error
}

// RefundKnownWalletDebitAmount restores only part of a debit without restoring
// more than that debit used.  A partial refund is released in the inverse of
// the debit priority: platform grants first, then recharge bonuses, and then
// paid recharge.  This leaves each bucket with the same net debit it would
// have had if the final amount had been charged once.
func RefundKnownWalletDebitAmount(tx *gorm.DB, debitEventID, refundEventID string, quota int) error {
	if tx == nil || debitEventID == "" || refundEventID == "" || quota <= 0 {
		return ErrWalletSourceInvalid
	}
	var existing WalletDebitRefundReceipt
	if err := tx.Where("refund_event_id = ?", refundEventID).First(&existing).Error; err == nil {
		if existing.DebitEventID == debitEventID && existing.Quota == quota {
			return nil
		}
		return ErrWalletSourceInvalid
	} else if !errors.Is(err, gorm.ErrRecordNotFound) {
		return err
	}
	var debit WalletDebitReceipt
	if err := tx.Where("event_id = ?", debitEventID).First(&debit).Error; err != nil {
		return err
	}
	var prior []WalletDebitRefundReceipt
	if err := tx.Where("debit_event_id = ?", debitEventID).Find(&prior).Error; err != nil {
		return err
	}
	usedRecharge, usedBonus, usedGrant := 0, 0, 0
	for _, receipt := range prior {
		usedRecharge += receipt.PlatformRechargeQuota
		usedBonus += receipt.RechargeBonusQuota
		usedGrant += receipt.PlatformGrantQuota
	}
	remaining := quota
	take := func(available int) int {
		amount := min(available, remaining)
		remaining -= amount
		return amount
	}
	// Do not let a damaged historic receipt turn a refund into a negative
	// allocation.  The remaining check below still rejects an over-refund.
	grant := take(max(0, debit.PlatformGrantQuota-usedGrant))
	bonus := take(max(0, debit.RechargeBonusQuota-usedBonus))
	recharge := take(max(0, debit.PlatformRechargeQuota-usedRecharge))
	if remaining != 0 {
		return ErrWalletSourceInvalid
	}
	balance, err := ensureWalletBalance(tx, debit.UserID)
	if err != nil {
		return err
	}
	balance.PlatformRechargeQuota += recharge
	balance.RechargeBonusQuota += bonus
	balance.PlatformGrantQuota += grant
	if err := tx.Model(&User{}).Where("id = ?", debit.UserID).Update("quota", gorm.Expr("quota + ?", quota)).Error; err != nil {
		return err
	}
	if err := tx.Save(balance).Error; err != nil {
		return err
	}
	return tx.Create(&WalletDebitRefundReceipt{DebitEventID: debitEventID, RefundEventID: refundEventID, UserID: debit.UserID, Quota: quota, PlatformRechargeQuota: recharge, RechargeBonusQuota: bonus, PlatformGrantQuota: grant}).Error
}
