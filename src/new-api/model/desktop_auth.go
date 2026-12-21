package model

import (
	"errors"

	"github.com/QuantumNous/new-api/common"
	"gorm.io/gorm"
)

// Desktop login (Fluxgate Agent) persistence. Every secret column holds a
// SHA-256 digest of a high-entropy opaque value; the values themselves are
// only ever returned to the desktop client once.

var (
	ErrDesktopGrantInvalid   = errors.New("desktop grant is invalid")
	ErrDesktopGrantReused    = errors.New("desktop grant was already used")
	ErrDesktopSessionInvalid = errors.New("desktop session is invalid")
)

// DesktopAuthCode is a short-lived, single-use authorization code issued by
// the consent page and redeemed once at POST /api/v1/desktop/token.
type DesktopAuthCode struct {
	Id            int    `json:"id"`
	CodeHash      string `json:"-" gorm:"type:char(64);not null;uniqueIndex"`
	UserId        int    `json:"user_id" gorm:"not null;index"`
	ClientId      string `json:"client_id" gorm:"type:varchar(64);not null"`
	RedirectUri   string `json:"redirect_uri" gorm:"type:varchar(255);not null"`
	CodeChallenge string `json:"-" gorm:"type:varchar(128);not null"`
	InstallIdHash string `json:"install_id_hash" gorm:"type:varchar(64)"`
	DeviceName    string `json:"device_name" gorm:"type:varchar(64)"`
	Os            string `json:"os" gorm:"type:varchar(32)"`
	AppVersion    string `json:"app_version" gorm:"type:varchar(40)"`
	CreatedAt     int64  `json:"created_at" gorm:"type:bigint;not null"`
	ExpiresAt     int64  `json:"expires_at" gorm:"type:bigint;not null;index"`
	UsedAt        int64  `json:"used_at" gorm:"type:bigint;not null;default:0"`
	// SessionId is the desktop session minted from this code; a replayed code
	// revokes it (RFC 6749 section 4.1.2).
	SessionId int `json:"session_id" gorm:"not null;default:0"`
}

// DesktopSession is one signed-in desktop installation. The access token is
// short-lived; the refresh token rotates on every use and the session ends
// at SessionExpiresAt regardless of refreshes.
type DesktopSession struct {
	Id               int    `json:"id"`
	UserId           int    `json:"user_id" gorm:"not null;index"`
	UserAuthVersion  int64  `json:"-" gorm:"type:bigint;not null"`
	ClientId         string `json:"client_id" gorm:"type:varchar(64);not null"`
	InstallIdHash    string `json:"install_id_hash" gorm:"type:varchar(64);index"`
	DeviceName       string `json:"device_name" gorm:"type:varchar(64)"`
	Os               string `json:"os" gorm:"type:varchar(32)"`
	AppVersion       string `json:"app_version" gorm:"type:varchar(40)"`
	AccessTokenHash  string `json:"-" gorm:"type:char(64);not null;uniqueIndex"`
	AccessExpiresAt  int64  `json:"access_expires_at" gorm:"type:bigint;not null"`
	RefreshTokenHash string `json:"-" gorm:"type:char(64);not null;uniqueIndex"`
	PrevRefreshHash  string `json:"-" gorm:"type:varchar(64);index"`
	SessionExpiresAt int64  `json:"session_expires_at" gorm:"type:bigint;not null"`
	CreatedAt        int64  `json:"created_at" gorm:"type:bigint;not null"`
	LastRefreshedAt  int64  `json:"last_refreshed_at" gorm:"type:bigint;not null;default:0"`
	LastIp           string `json:"last_ip" gorm:"type:varchar(64)"`
	RevokedAt        int64  `json:"revoked_at" gorm:"type:bigint;not null;default:0"`
	RevokedReason    string `json:"revoked_reason" gorm:"type:varchar(64)"`
}

// DesktopKey maps a user, a client kind and an installation to the relay API
// token (tokens table) the desktop client uses for that kind.
type DesktopKey struct {
	Id            int    `json:"id"`
	UserId        int    `json:"user_id" gorm:"not null;uniqueIndex:idx_desktop_keys_owner,priority:1"`
	ClientKind    string `json:"client_kind" gorm:"type:varchar(32);not null;uniqueIndex:idx_desktop_keys_owner,priority:2"`
	InstallIdHash string `json:"install_id_hash" gorm:"type:varchar(64);not null;uniqueIndex:idx_desktop_keys_owner,priority:3"`
	TokenId       int    `json:"token_id" gorm:"not null;index"`
	CreatedAt     int64  `json:"created_at" gorm:"type:bigint;not null"`
	UpdatedAt     int64  `json:"updated_at" gorm:"type:bigint;not null"`
	RevokedAt     int64  `json:"revoked_at" gorm:"type:bigint;not null;default:0"`
}

func CreateDesktopAuthCode(code *DesktopAuthCode) error {
	return DB.Create(code).Error
}

// ConsumeDesktopAuthCode marks the code used and returns it. Any second
// redemption fails with ErrDesktopGrantReused and returns the stored row so
// the caller can revoke the session issued from it.
func ConsumeDesktopAuthCode(codeHash string, now int64) (*DesktopAuthCode, error) {
	var code DesktopAuthCode
	if err := DB.Where("code_hash = ?", codeHash).First(&code).Error; err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			return nil, ErrDesktopGrantInvalid
		}
		return nil, err
	}
	result := DB.Model(&DesktopAuthCode{}).Where("id = ? AND used_at = ?", code.Id, 0).Update("used_at", now)
	if result.Error != nil {
		return nil, result.Error
	}
	if result.RowsAffected != 1 {
		return &code, ErrDesktopGrantReused
	}
	code.UsedAt = now
	return &code, nil
}

func SetDesktopAuthCodeSession(codeId int, sessionId int) error {
	return DB.Model(&DesktopAuthCode{}).Where("id = ?", codeId).Update("session_id", sessionId).Error
}

// DeleteExpiredDesktopAuthCodes removes codes that can no longer be redeemed.
func DeleteExpiredDesktopAuthCodes(before int64) error {
	return DB.Where("expires_at < ?", before).Delete(&DesktopAuthCode{}).Error
}

func CreateDesktopSession(session *DesktopSession) error {
	return DB.Create(session).Error
}

func GetDesktopSessionByAccessHash(accessHash string) (*DesktopSession, error) {
	var session DesktopSession
	if err := DB.Where("access_token_hash = ?", accessHash).First(&session).Error; err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			return nil, ErrDesktopSessionInvalid
		}
		return nil, err
	}
	return &session, nil
}

// GetDesktopSessionForRefresh resolves the current hash and revokes a replayed session.
func GetDesktopSessionForRefresh(currentRefreshHash string) (*DesktopSession, error) {
	var session DesktopSession
	err := DB.Where("refresh_token_hash = ?", currentRefreshHash).First(&session).Error
	if errors.Is(err, gorm.ErrRecordNotFound) {
		var replayed DesktopSession
		if DB.Where("prev_refresh_hash = ?", currentRefreshHash).First(&replayed).Error == nil {
			_ = RevokeDesktopSession(replayed.Id, "refresh_token_reused")
			return nil, ErrDesktopGrantReused
		}
		return nil, ErrDesktopGrantInvalid
	}
	if err != nil {
		return nil, err
	}
	if session.RevokedAt != 0 {
		return nil, ErrDesktopSessionInvalid
	}
	return &session, nil
}

// RotateDesktopSession changes credentials only while the owner is enabled.
func RotateDesktopSession(session *DesktopSession, next DesktopSession) (*DesktopSession, error) {
	currentRefreshHash := session.RefreshTokenHash
	enabledOwners := DB.Model(&User{}).Select("id").Where("status = ?", common.UserStatusEnabled)
	result := DB.Model(&DesktopSession{}).
		Where("id = ? AND refresh_token_hash = ? AND revoked_at = ?", session.Id, currentRefreshHash, 0).
		Where("user_id IN (?)", enabledOwners).
		Updates(map[string]any{
			"access_token_hash":  next.AccessTokenHash,
			"access_expires_at":  next.AccessExpiresAt,
			"refresh_token_hash": next.RefreshTokenHash,
			"prev_refresh_hash":  currentRefreshHash,
			"last_refreshed_at":  next.LastRefreshedAt,
			"last_ip":            next.LastIp,
		})
	if result.Error != nil {
		return nil, result.Error
	}
	if result.RowsAffected != 1 {
		return nil, ErrDesktopSessionInvalid
	}
	session.AccessTokenHash = next.AccessTokenHash
	session.AccessExpiresAt = next.AccessExpiresAt
	session.RefreshTokenHash = next.RefreshTokenHash
	session.PrevRefreshHash = currentRefreshHash
	session.LastRefreshedAt = next.LastRefreshedAt
	session.LastIp = next.LastIp
	return session, nil
}

func RevokeDesktopSession(id int, reason string) error {
	return DB.Model(&DesktopSession{}).Where("id = ? AND revoked_at = ?", id, 0).
		Updates(map[string]any{"revoked_at": common.GetTimestamp(), "revoked_reason": reason}).Error
}

func GetDesktopKey(userId int, clientKind string, installIdHash string) (*DesktopKey, error) {
	var key DesktopKey
	err := DB.Where("user_id = ? AND client_kind = ? AND install_id_hash = ?", userId, clientKind, installIdHash).First(&key).Error
	if err != nil {
		return nil, err
	}
	return &key, nil
}

func GetDesktopKeyByToken(userId int, clientKind string, tokenId int) (*DesktopKey, error) {
	var key DesktopKey
	err := DB.Where("user_id = ? AND client_kind = ? AND token_id = ?", userId, clientKind, tokenId).First(&key).Error
	if err != nil {
		return nil, err
	}
	return &key, nil
}

// BindDesktopKey creates token and points the (user, kind, install) mapping
// at it in one transaction. When previous is non-nil its mapping row is
// updated (and its old token, if any, deleted) instead of inserting a row. A
// concurrent insert for the same owner fails on the unique index and rolls
// back the token too.
func BindDesktopKey(token *Token, mapping *DesktopKey, previous *DesktopKey) error {
	var oldToken *Token
	err := DB.Transaction(func(tx *gorm.DB) error {
		if err := tx.Create(token).Error; err != nil {
			return err
		}
		mapping.TokenId = token.Id
		if previous == nil {
			return tx.Create(mapping).Error
		}
		var existing Token
		if err := tx.Where("id = ? AND user_id = ?", previous.TokenId, previous.UserId).First(&existing).Error; err == nil {
			oldToken = &existing
			if err := tx.Delete(&existing).Error; err != nil {
				return err
			}
		} else if !errors.Is(err, gorm.ErrRecordNotFound) {
			return err
		}
		result := tx.Model(&DesktopKey{}).Where("id = ? AND token_id = ?", previous.Id, previous.TokenId).
			Updates(map[string]any{"token_id": token.Id, "updated_at": mapping.UpdatedAt, "revoked_at": 0})
		if result.Error != nil {
			return result.Error
		}
		if result.RowsAffected != 1 {
			return gorm.ErrDuplicatedKey
		}
		mapping.Id = previous.Id
		return nil
	})
	if err == nil && oldToken != nil {
		if cacheErr := invalidateTokenCacheForMutation(oldToken.Key); cacheErr != nil {
			common.SysLog(common.LogText("failed to invalidate replaced desktop token cache: %s", cacheErr.Error()))
		}
	}
	return err
}

// RevokeDesktopKey deletes the relay token behind mapping and remembers the
// revocation so renew requests can report WORKBENCH_KEY_REVOKED.
func RevokeDesktopKey(mapping *DesktopKey) error {
	token, err := GetTokenByIds(mapping.TokenId, mapping.UserId)
	if err == nil {
		if err := token.Delete(); err != nil {
			return err
		}
	} else if !errors.Is(err, gorm.ErrRecordNotFound) {
		return err
	}
	return DB.Model(&DesktopKey{}).Where("id = ?", mapping.Id).
		Updates(map[string]any{"revoked_at": common.GetTimestamp(), "updated_at": common.GetTimestamp()}).Error
}

// FindWorkbenchTokenByKey returns the live token with this key when it backs
// a workbench mapping.
func FindWorkbenchTokenByKey(key string) (*Token, error) {
	var token Token
	if err := DB.Where(&Token{Key: key}).First(&token).Error; err != nil {
		return nil, err
	}
	if _, err := GetDesktopKeyByToken(token.UserId, "workbench", token.Id); err != nil {
		return nil, err
	}
	return &token, nil
}

// UpdateDesktopKeyTokenExpiry extends a workbench token's lifetime.
func UpdateDesktopKeyTokenExpiry(token *Token, expiresAt int64) error {
	if cacheErr := invalidateTokenCacheForMutation(token.Key); cacheErr != nil {
		common.SysLog(common.LogText("failed to invalidate desktop token cache before renew: %s", cacheErr.Error()))
	}
	return DB.Model(&Token{}).Where("id = ?", token.Id).
		Updates(map[string]any{"expired_time": expiresAt, "status": common.TokenStatusEnabled}).Error
}
