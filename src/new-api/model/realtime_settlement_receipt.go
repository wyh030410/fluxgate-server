package model

import (
	"errors"
	"strings"

	"github.com/QuantumNous/new-api/common"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

// RealtimeSettlementReceipt is the durable boundary for one OpenAI Realtime
// response. Event delivery can be retried after a websocket reconnect, so an
// in-memory connection map is not sufficient to decide whether it is billable.
// The key is protocol identity (response.id, or the legacy event_id fallback),
// never a usage value.
type RealtimeSettlementReceipt struct {
	Id        int    `gorm:"primaryKey"`
	UserId    int    `gorm:"uniqueIndex:idx_realtime_settlement_event,priority:1"`
	EventKey  string `gorm:"type:varchar(191);uniqueIndex:idx_realtime_settlement_event,priority:2"`
	CreatedAt int64  `gorm:"bigint"`
}

// ClaimRealtimeSettlement inserts a durable delivery receipt before the
// legacy realtime debit. A false result means another connection (or a prior
// process) has already accepted this logical response. Callers must release a
// successful claim if the subsequent debit fails so a safe retry is possible.
func ClaimRealtimeSettlement(userID int, eventKey string) (bool, error) {
	if userID <= 0 || strings.TrimSpace(eventKey) == "" {
		return false, errors.New("invalid realtime settlement identity")
	}
	row := RealtimeSettlementReceipt{UserId: userID, EventKey: eventKey, CreatedAt: common.GetTimestamp()}
	result := DB.Clauses(clause.OnConflict{Columns: []clause.Column{{Name: "user_id"}, {Name: "event_key"}}, DoNothing: true}).Create(&row)
	if result.Error != nil {
		return false, result.Error
	}
	return result.RowsAffected == 1, nil
}

// ReleaseRealtimeSettlement removes an unbilled claim after the debit failed.
// It is deliberately scoped to the same user/event pair and is idempotent.
func ReleaseRealtimeSettlement(userID int, eventKey string) error {
	return DB.Where("user_id = ? AND event_key = ?", userID, eventKey).Delete(&RealtimeSettlementReceipt{}).Error
}
