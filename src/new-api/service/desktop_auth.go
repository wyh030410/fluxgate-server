package service

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/QuantumNous/new-api/common"
	"github.com/QuantumNous/new-api/model"
	"github.com/QuantumNous/new-api/setting/operation_setting"
	"gorm.io/gorm"
)

// Desktop login for the Fluxgate Agent desktop app: authorization code + PKCE
// (S256) with a loopback redirect, opaque rotating desktop sessions, and
// per-installation relay API keys. See docs/DESKTOP-LOGIN.md at the
// repository root for the contract.

const (
	DesktopDefaultClientID = "fluxgate-agent"

	// DesktopClientKindStudioClaude is the only client kind keys/ensure
	// issues: the gateway offers Claude desktop keys only. desktop_keys rows
	// of earlier kinds (studio, studio_openai) are left in place and ignored.
	DesktopClientKindStudioClaude = "studio_claude"
	DesktopClientKindWorkbench    = "workbench"

	DesktopWorkbenchPurpose  = "model_gateway"
	DesktopWorkbenchAudience = "fluxgate-gateway:workbench"

	desktopAccessTokenPrefix  = "fgd_at_"
	desktopRefreshTokenPrefix = "fgd_rt_"
	desktopAuthCodePrefix     = "fgd_ac_"

	desktopWorkbenchDefaultTTL = 12 * 60 * 60
	desktopWorkbenchMinTTL     = 5 * 60
	desktopWorkbenchMaxTTL     = 7 * 24 * 60 * 60
)

var (
	desktopCodeChallengePattern = regexp.MustCompile(`^[A-Za-z0-9_-]{43}$`)
	desktopCodeVerifierPattern  = regexp.MustCompile(`^[A-Za-z0-9._~-]{43,128}$`)
	desktopInstallHashPattern   = regexp.MustCompile(`^[0-9a-f]{64}$`)
	desktopWorkbenchInstallID   = regexp.MustCompile(`^[0-9a-f]{16,64}$`)
	desktopLabelPattern         = regexp.MustCompile(`^[\p{L}\p{N} ._+()-]*$`)
)

// DesktopError is a client-facing desktop API failure. Reason is the stable
// machine code the desktop client parses; OAuthError is the RFC 6749 code
// for the token endpoint.
type DesktopError struct {
	Status     int
	Reason     string
	OAuthError string
	Message    string
	RetryAfter int64
}

func (e *DesktopError) Error() string { return e.Reason + ": " + e.Message }

func desktopErr(status int, reason, oauthError, message string) *DesktopError {
	return &DesktopError{Status: status, Reason: reason, OAuthError: oauthError, Message: message}
}

var (
	errDesktopInvalidGrant   = desktopErr(http.StatusBadRequest, "DESKTOP_CODE_INVALID", "invalid_grant", "authorization code is invalid, expired or already used")
	errDesktopInvalidRefresh = desktopErr(http.StatusUnauthorized, "DESKTOP_SESSION_REVOKED", "invalid_grant", "refresh token is invalid or the desktop session has ended")
	errDesktopTokenInvalid   = desktopErr(http.StatusUnauthorized, "DESKTOP_TOKEN_INVALID", "invalid_token", "desktop access token is invalid")
	errDesktopTokenExpired   = desktopErr(http.StatusUnauthorized, "DESKTOP_TOKEN_EXPIRED", "invalid_token", "desktop access token has expired")
	errDesktopSessionRevoked = desktopErr(http.StatusUnauthorized, "DESKTOP_SESSION_REVOKED", "invalid_token", "desktop session has been revoked")
	errDesktopKeyUnavailable = desktopErr(http.StatusConflict, "DESKTOP_KEY_UNAVAILABLE", "", "a desktop key cannot be issued for this account")
)

// ---- configuration (environment, read on use so changes need no rebuild) ----

func DesktopAllowedClientIDs() []string {
	raw := common.GetEnvOrDefaultString("DESKTOP_OAUTH_CLIENT_IDS", DesktopDefaultClientID)
	ids := make([]string, 0, 2)
	for id := range strings.SplitSeq(raw, ",") {
		if id = strings.TrimSpace(id); id != "" {
			ids = append(ids, id)
		}
	}
	return ids
}

func DesktopClientAllowed(clientID string) bool {
	return clientID != "" && slices.Contains(DesktopAllowedClientIDs(), clientID)
}

func desktopPositiveEnv(name string, def int) int64 {
	v := common.GetEnvOrDefault(name, def)
	if v <= 0 {
		return int64(def)
	}
	return int64(v)
}

func DesktopAuthCodeTTL() int64 { return desktopPositiveEnv("DESKTOP_AUTH_CODE_TTL_SECONDS", 120) }
func DesktopAccessTokenTTL() int64 {
	return desktopPositiveEnv("DESKTOP_ACCESS_TOKEN_TTL_SECONDS", 3600)
}
func DesktopSessionTTL() int64      { return desktopPositiveEnv("DESKTOP_SESSION_TTL_SECONDS", 90*24*3600) }
func DesktopKeyEnsureLimit() int    { return int(desktopPositiveEnv("DESKTOP_KEY_RATE_LIMIT", 30)) }
func DesktopKeyEnsureWindow() int64 { return desktopPositiveEnv("DESKTOP_KEY_RATE_LIMIT_DURATION", 60) }

// ---- primitives ----

func desktopHash(value string) string {
	sum := sha256.Sum256([]byte(value))
	return hex.EncodeToString(sum[:])
}

func newDesktopSecret(prefix string) (string, error) {
	buf := make([]byte, 32)
	if _, err := rand.Read(buf); err != nil {
		return "", err
	}
	return prefix + base64.RawURLEncoding.EncodeToString(buf), nil
}

// VerifyDesktopPKCE checks an RFC 7636 S256 code verifier against the stored
// challenge in constant time.
func VerifyDesktopPKCE(verifier, challenge string) bool {
	if !desktopCodeVerifierPattern.MatchString(verifier) || !desktopCodeChallengePattern.MatchString(challenge) {
		return false
	}
	sum := sha256.Sum256([]byte(verifier))
	computed := base64.RawURLEncoding.EncodeToString(sum[:])
	return subtle.ConstantTimeCompare([]byte(computed), []byte(challenge)) == 1
}

// ValidDesktopRedirectURI accepts only http://127.0.0.1:<port>/callback, the
// loopback listener the desktop app opens (RFC 8252 section 7.3).
func ValidDesktopRedirectURI(raw string) bool {
	if raw == "" || len(raw) > 255 {
		return false
	}
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "http" || u.User != nil || u.RawQuery != "" || u.Fragment != "" || u.Opaque != "" {
		return false
	}
	if u.Hostname() != "127.0.0.1" || u.Path != "/callback" || u.RawPath != "" {
		return false
	}
	port, err := strconv.Atoi(u.Port())
	if err != nil || port < 1 || port > 65535 || strconv.Itoa(port) != u.Port() {
		return false
	}
	return u.String() == raw
}

func cleanDesktopLabel(value string, maxLen int) string {
	value = strings.TrimSpace(value)
	if len(value) > maxLen || !desktopLabelPattern.MatchString(value) {
		return ""
	}
	return value
}

// MaskDesktopEmail keeps the first character of the local part and the
// domain: ada@example.test -> a***@example.test.
func MaskDesktopEmail(email string) string {
	local, domain, ok := strings.Cut(strings.TrimSpace(email), "@")
	if !ok || local == "" || domain == "" {
		return ""
	}
	return string([]rune(local)[:1]) + "***@" + domain
}

// ---- authorization ----

// DesktopAuthorizeRequest carries the validated /oauth/desktop/authorize
// query parameters.
type DesktopAuthorizeRequest struct {
	ClientID            string `json:"client_id"`
	RedirectURI         string `json:"redirect_uri"`
	CodeChallenge       string `json:"code_challenge"`
	CodeChallengeMethod string `json:"code_challenge_method"`
	State               string `json:"state"`
	InstallIDHash       string `json:"install_id_hash"`
	DeviceName          string `json:"device_name"`
	OS                  string `json:"os"`
	AppVersion          string `json:"app_version"`
}

// ValidateClient checks the parts that decide whether redirecting back to
// the client is safe at all. Failures must be shown, never redirected.
func (r *DesktopAuthorizeRequest) ValidateClient() error {
	if !DesktopClientAllowed(r.ClientID) {
		return errors.New("unknown client_id")
	}
	if !ValidDesktopRedirectURI(r.RedirectURI) {
		return errors.New("redirect_uri must be http://127.0.0.1:<port>/callback")
	}
	return nil
}

// ValidateParams checks the remaining parameters; failures are reported to
// the client as error=invalid_request on the redirect URI.
func (r *DesktopAuthorizeRequest) ValidateParams() error {
	if r.CodeChallengeMethod != "S256" {
		return errors.New("code_challenge_method must be S256")
	}
	if !desktopCodeChallengePattern.MatchString(r.CodeChallenge) {
		return errors.New("code_challenge is malformed")
	}
	if r.State == "" || len(r.State) > 512 {
		return errors.New("state is required")
	}
	if r.InstallIDHash != "" && !desktopInstallHashPattern.MatchString(r.InstallIDHash) {
		return errors.New("install_id_hash is malformed")
	}
	r.DeviceName = cleanDesktopLabel(r.DeviceName, 64)
	r.OS = cleanDesktopLabel(r.OS, 32)
	r.AppVersion = cleanDesktopLabel(r.AppVersion, 40)
	return nil
}

// DesktopRedirect builds redirect_uri?<params>&state=<state>.
func DesktopRedirect(redirectURI string, state string, params map[string]string) string {
	q := url.Values{}
	for k, v := range params {
		q.Set(k, v)
	}
	if state != "" {
		q.Set("state", state)
	}
	return redirectURI + "?" + q.Encode()
}

// IssueDesktopAuthCode records the approved request and returns the raw
// single-use code.
func IssueDesktopAuthCode(userID int, req *DesktopAuthorizeRequest) (string, error) {
	raw, err := newDesktopSecret(desktopAuthCodePrefix)
	if err != nil {
		return "", err
	}
	now := common.GetTimestamp()
	_ = model.DeleteExpiredDesktopAuthCodes(now - 3600)
	code := &model.DesktopAuthCode{
		CodeHash:      desktopHash(raw),
		UserId:        userID,
		ClientId:      req.ClientID,
		RedirectUri:   req.RedirectURI,
		CodeChallenge: req.CodeChallenge,
		InstallIdHash: req.InstallIDHash,
		DeviceName:    req.DeviceName,
		Os:            req.OS,
		AppVersion:    req.AppVersion,
		CreatedAt:     now,
		ExpiresAt:     now + DesktopAuthCodeTTL(),
	}
	if err := model.CreateDesktopAuthCode(code); err != nil {
		return "", err
	}
	return raw, nil
}

// DesktopTokenGrant is the issued token pair.
type DesktopTokenGrant struct {
	AccessToken      string
	RefreshToken     string
	AccessExpiresAt  int64
	SessionExpiresAt int64
	Session          *model.DesktopSession
	User             *model.UserBase
}

func desktopActiveUser(userID int) (*model.UserBase, error) {
	user, err := model.GetUserCache(userID)
	if err != nil {
		return nil, err
	}
	if user.Status != common.UserStatusEnabled {
		return nil, errors.New("user is not enabled")
	}
	return user, nil
}

// ExchangeDesktopAuthCode redeems an authorization code (single use,
// expiry, client, redirect URI and PKCE all enforced) for a new session.
func ExchangeDesktopAuthCode(clientID, rawCode, verifier, redirectURI, ip string) (*DesktopTokenGrant, error) {
	if rawCode == "" || verifier == "" || redirectURI == "" {
		return nil, desktopErr(http.StatusBadRequest, "DESKTOP_REQUEST_INVALID", "invalid_request", "code, code_verifier and redirect_uri are required")
	}
	now := common.GetTimestamp()
	code, err := model.ConsumeDesktopAuthCode(desktopHash(rawCode), now)
	if errors.Is(err, model.ErrDesktopGrantReused) {
		if code != nil && code.SessionId != 0 {
			_ = model.RevokeDesktopSession(code.SessionId, "auth_code_reused")
		}
		return nil, errDesktopInvalidGrant
	}
	if errors.Is(err, model.ErrDesktopGrantInvalid) {
		return nil, errDesktopInvalidGrant
	}
	if err != nil {
		return nil, err
	}
	if code.ExpiresAt < now || code.ClientId != clientID || code.RedirectUri != redirectURI || !VerifyDesktopPKCE(verifier, code.CodeChallenge) {
		return nil, errDesktopInvalidGrant
	}
	user, err := desktopActiveUser(code.UserId)
	if err != nil {
		return nil, errDesktopInvalidGrant
	}
	grant, err := newDesktopTokenPair(now)
	if err != nil {
		return nil, err
	}
	session := &model.DesktopSession{
		UserId:           user.Id,
		UserAuthVersion:  user.AuthVersion,
		ClientId:         code.ClientId,
		InstallIdHash:    code.InstallIdHash,
		DeviceName:       code.DeviceName,
		Os:               code.Os,
		AppVersion:       code.AppVersion,
		AccessTokenHash:  desktopHash(grant.AccessToken),
		AccessExpiresAt:  grant.AccessExpiresAt,
		RefreshTokenHash: desktopHash(grant.RefreshToken),
		SessionExpiresAt: now + DesktopSessionTTL(),
		CreatedAt:        now,
		LastRefreshedAt:  now,
		LastIp:           truncateAuthMetadata(ip, 64),
	}
	if err := model.CreateDesktopSession(session); err != nil {
		return nil, err
	}
	if err := model.SetDesktopAuthCodeSession(code.Id, session.Id); err != nil {
		common.SysError(common.LogText("desktop auth code session link failed (code_id=%d): %v", code.Id, err))
	}
	grant.SessionExpiresAt = session.SessionExpiresAt
	grant.Session = session
	grant.User = user
	return grant, nil
}

func newDesktopTokenPair(now int64) (*DesktopTokenGrant, error) {
	access, err := newDesktopSecret(desktopAccessTokenPrefix)
	if err != nil {
		return nil, err
	}
	refresh, err := newDesktopSecret(desktopRefreshTokenPrefix)
	if err != nil {
		return nil, err
	}
	return &DesktopTokenGrant{AccessToken: access, RefreshToken: refresh, AccessExpiresAt: now + DesktopAccessTokenTTL()}, nil
}

// RefreshDesktopSession rotates the refresh token. The session lifetime is
// absolute: refreshing never extends SessionExpiresAt.
func RefreshDesktopSession(clientID, rawRefresh, ip string) (*DesktopTokenGrant, error) {
	if !strings.HasPrefix(rawRefresh, desktopRefreshTokenPrefix) {
		return nil, errDesktopInvalidRefresh
	}
	session, err := model.GetDesktopSessionForRefresh(desktopHash(rawRefresh))
	if errors.Is(err, model.ErrDesktopGrantInvalid) || errors.Is(err, model.ErrDesktopGrantReused) || errors.Is(err, model.ErrDesktopSessionInvalid) {
		return nil, errDesktopInvalidRefresh
	}
	if err != nil {
		return nil, err
	}
	var owner model.User
	err = model.DB.Select("status").First(&owner, session.UserId).Error
	if errors.Is(err, gorm.ErrRecordNotFound) || (err == nil && owner.Status != common.UserStatusEnabled) {
		return nil, errDesktopInvalidRefresh
	}
	if err != nil {
		return nil, err
	}
	now := common.GetTimestamp()
	grant, err := newDesktopTokenPair(now)
	if err != nil {
		return nil, err
	}
	session, err = model.RotateDesktopSession(session, model.DesktopSession{
		AccessTokenHash:  desktopHash(grant.AccessToken),
		AccessExpiresAt:  grant.AccessExpiresAt,
		RefreshTokenHash: desktopHash(grant.RefreshToken),
		LastRefreshedAt:  now,
		LastIp:           truncateAuthMetadata(ip, 64),
	})
	if errors.Is(err, model.ErrDesktopSessionInvalid) {
		return nil, errDesktopInvalidRefresh
	}
	if err != nil {
		return nil, err
	}
	user, verr := validateDesktopSessionState(session, now)
	if verr != nil || session.ClientId != clientID {
		if verr == nil {
			_ = model.RevokeDesktopSession(session.Id, "client_mismatch")
		}
		return nil, errDesktopInvalidRefresh
	}
	grant.AccessExpiresAt = min(grant.AccessExpiresAt, session.SessionExpiresAt)
	grant.SessionExpiresAt = session.SessionExpiresAt
	grant.Session = session
	grant.User = user
	return grant, nil
}

// validateDesktopSessionState rejects revoked or expired sessions and sessions
// whose owner was disabled, deleted or changed credentials (AuthVersion).
func validateDesktopSessionState(session *model.DesktopSession, now int64) (*model.UserBase, error) {
	if session.RevokedAt != 0 {
		return nil, errDesktopSessionRevoked
	}
	if session.SessionExpiresAt <= now {
		return nil, errDesktopSessionRevoked
	}
	user, err := model.GetUserCache(session.UserId)
	if errors.Is(err, gorm.ErrRecordNotFound) {
		_ = model.RevokeDesktopSession(session.Id, "user_deleted")
		return nil, errDesktopSessionRevoked
	}
	if err != nil {
		return nil, err
	}
	if user.AuthVersion != session.UserAuthVersion {
		_ = model.RevokeDesktopSession(session.Id, "user_auth_changed")
		return nil, errDesktopSessionRevoked
	}
	return user, nil
}

// AuthenticateDesktopAccessToken resolves a bearer access token. A disabled
// user still authenticates so key issuance can answer 409.
func AuthenticateDesktopAccessToken(raw string) (*model.DesktopSession, *model.UserBase, error) {
	if !strings.HasPrefix(raw, desktopAccessTokenPrefix) {
		return nil, nil, errDesktopTokenInvalid
	}
	session, err := model.GetDesktopSessionByAccessHash(desktopHash(raw))
	if errors.Is(err, model.ErrDesktopSessionInvalid) {
		return nil, nil, errDesktopTokenInvalid
	}
	if err != nil {
		return nil, nil, err
	}
	now := common.GetTimestamp()
	user, err := validateDesktopSessionState(session, now)
	if err != nil {
		return nil, nil, err
	}
	if session.AccessExpiresAt <= now {
		return nil, nil, errDesktopTokenExpired
	}
	return session, user, nil
}

// ---- keys ----

func desktopKeyName(kind string) string {
	if kind == DesktopClientKindWorkbench {
		return "Fluxgate Agent Workbench"
	}
	return fmt.Sprintf("Fluxgate Agent (%s)", kind)
}

// DesktopIssuedKey is a relay API key handed to the desktop client.
type DesktopIssuedKey struct {
	Key       string
	KeyID     string
	Token     *model.Token
	Mapping   *model.DesktopKey
	IssuedAt  int64
	ExpiresAt int64
}

func desktopIssued(token *model.Token, mapping *model.DesktopKey) *DesktopIssuedKey {
	return &DesktopIssuedKey{
		Key:       "sk-" + token.Key,
		KeyID:     strconv.Itoa(token.Id),
		Token:     token,
		Mapping:   mapping,
		IssuedAt:  token.CreatedTime,
		ExpiresAt: token.ExpiredTime,
	}
}

// desktopKeyIssuable reports whether user may hold a new or existing desktop
// key: enabled and with remaining quota.
func desktopKeyIssuable(user *model.UserBase) bool {
	return user.Status == common.UserStatusEnabled && user.Quota > 0
}

// EnsureDesktopKey returns the user's studio_claude API token for the
// installation, creating it on first use or after the user deleted it. A
// token an admin disabled is not replaced: the caller gets
// DESKTOP_KEY_UNAVAILABLE.
func EnsureDesktopKey(user *model.UserBase, installIDHash string) (*DesktopIssuedKey, error) {
	kind := DesktopClientKindStudioClaude
	if !desktopKeyIssuable(user) {
		return nil, errDesktopKeyUnavailable
	}
	for range 2 {
		mapping, err := model.GetDesktopKey(user.Id, kind, installIDHash)
		if err != nil && !errors.Is(err, gorm.ErrRecordNotFound) {
			return nil, err
		}
		if mapping != nil && mapping.RevokedAt == 0 {
			token, err := model.GetTokenByIds(mapping.TokenId, user.Id)
			if err == nil {
				if token.Status != common.TokenStatusEnabled {
					return nil, errDesktopKeyUnavailable
				}
				return desktopIssued(token, mapping), nil
			}
			if !errors.Is(err, gorm.ErrRecordNotFound) {
				return nil, err
			}
		}
		issued, err := createDesktopKey(user, kind, installIDHash, -1, mapping)
		if errors.Is(err, gorm.ErrDuplicatedKey) || isDesktopUniqueViolation(err) {
			continue // a concurrent request created it; read it back
		}
		return issued, err
	}
	return nil, errDesktopKeyUnavailable
}

func createDesktopKey(user *model.UserBase, kind string, installIDHash string, expiresAt int64, previous *model.DesktopKey) (*DesktopIssuedKey, error) {
	count, err := model.CountUserTokens(user.Id)
	if err != nil {
		return nil, err
	}
	if int(count) >= operation_setting.GetMaxUserTokens() {
		return nil, errDesktopKeyUnavailable
	}
	key, err := common.GenerateKey()
	if err != nil {
		return nil, err
	}
	now := common.GetTimestamp()
	emptyIPs := ""
	token := &model.Token{
		UserId:              user.Id,
		Name:                desktopKeyName(kind),
		Key:                 key,
		Status:              common.TokenStatusEnabled,
		CreatedTime:         now,
		AccessedTime:        now,
		ExpiredTime:         expiresAt,
		UnlimitedQuota:      true,
		AllowIps:            &emptyIPs,
		AllowUserQuotaQuery: true,
	}
	mapping := &model.DesktopKey{UserId: user.Id, ClientKind: kind, InstallIdHash: installIDHash, CreatedAt: now, UpdatedAt: now}
	if err := model.BindDesktopKey(token, mapping, previous); err != nil {
		return nil, err
	}
	return desktopIssued(token, mapping), nil
}

func isDesktopUniqueViolation(err error) bool {
	if err == nil {
		return false
	}
	msg := strings.ToLower(err.Error())
	return strings.Contains(msg, "unique") || strings.Contains(msg, "duplicate")
}

// ---- workbench keys (short-lived, renewable) ----

type DesktopWorkbenchIssueRequest struct {
	Purpose    string `json:"purpose"`
	Audience   string `json:"audience"`
	InstallID  string `json:"install_id"`
	Client     string `json:"client"`
	TTLSeconds int64  `json:"ttl_seconds"`
}

func desktopWorkbenchTTL(requested int64) int64 {
	if requested <= 0 {
		return desktopWorkbenchDefaultTTL
	}
	return min(max(requested, desktopWorkbenchMinTTL), desktopWorkbenchMaxTTL)
}

// IssueDesktopWorkbenchKey replaces the installation's workbench key with a
// fresh short-lived one (the client only asks when it has no usable key).
func IssueDesktopWorkbenchKey(user *model.UserBase, req *DesktopWorkbenchIssueRequest) (*DesktopIssuedKey, error) {
	if req.Purpose != DesktopWorkbenchPurpose || req.Audience != DesktopWorkbenchAudience {
		return nil, desktopErr(http.StatusBadRequest, "WORKBENCH_PURPOSE_INVALID", "", "purpose or audience is not supported")
	}
	if !desktopWorkbenchInstallID.MatchString(req.InstallID) {
		return nil, desktopErr(http.StatusBadRequest, "WORKBENCH_INSTALL_INVALID", "", "install_id is malformed")
	}
	if !desktopKeyIssuable(user) {
		return nil, errDesktopKeyUnavailable
	}
	expiresAt := common.GetTimestamp() + desktopWorkbenchTTL(req.TTLSeconds)
	for range 2 {
		previous, err := model.GetDesktopKey(user.Id, DesktopClientKindWorkbench, req.InstallID)
		if err != nil && !errors.Is(err, gorm.ErrRecordNotFound) {
			return nil, err
		}
		issued, err := createDesktopKey(user, DesktopClientKindWorkbench, req.InstallID, expiresAt, previous)
		if errors.Is(err, gorm.ErrDuplicatedKey) || isDesktopUniqueViolation(err) {
			continue
		}
		return issued, err
	}
	return nil, errDesktopKeyUnavailable
}

func desktopWorkbenchMapping(userID int, keyID string) (*model.DesktopKey, error) {
	tokenID, err := strconv.Atoi(keyID)
	if err != nil || tokenID <= 0 {
		return nil, desktopErr(http.StatusNotFound, "WORKBENCH_KEY_NOT_FOUND", "", "workbench key not found")
	}
	mapping, err := model.GetDesktopKeyByToken(userID, DesktopClientKindWorkbench, tokenID)
	if errors.Is(err, gorm.ErrRecordNotFound) {
		return nil, desktopErr(http.StatusNotFound, "WORKBENCH_KEY_NOT_FOUND", "", "workbench key not found")
	}
	return mapping, err
}

// RenewDesktopWorkbenchKey extends a live workbench key by the default TTL.
func RenewDesktopWorkbenchKey(user *model.UserBase, keyID string) (*DesktopIssuedKey, error) {
	mapping, err := desktopWorkbenchMapping(user.Id, keyID)
	if err != nil {
		return nil, err
	}
	if mapping.RevokedAt != 0 {
		return nil, desktopErr(http.StatusForbidden, "WORKBENCH_KEY_REVOKED", "", "workbench key was revoked")
	}
	token, err := model.GetTokenByIds(mapping.TokenId, user.Id)
	if errors.Is(err, gorm.ErrRecordNotFound) {
		return nil, desktopErr(http.StatusForbidden, "WORKBENCH_KEY_REVOKED", "", "workbench key was revoked")
	}
	if err != nil {
		return nil, err
	}
	now := common.GetTimestamp()
	if token.Status == common.TokenStatusDisabled {
		return nil, desktopErr(http.StatusForbidden, "WORKBENCH_KEY_REVOKED", "", "workbench key was revoked")
	}
	if token.ExpiredTime != -1 && token.ExpiredTime <= now {
		return nil, desktopErr(http.StatusGone, "WORKBENCH_KEY_EXPIRED", "", "workbench key has expired")
	}
	if !desktopKeyIssuable(user) {
		return nil, errDesktopKeyUnavailable
	}
	expiresAt := now + desktopWorkbenchDefaultTTL
	if err := model.UpdateDesktopKeyTokenExpiry(token, expiresAt); err != nil {
		return nil, err
	}
	token.ExpiredTime = expiresAt
	issued := desktopIssued(token, mapping)
	issued.IssuedAt = now
	return issued, nil
}

// RevokeDesktopWorkbenchKey revokes keyID owned by userID. When the caller
// authenticated with the workbench key itself, presentedTokenID must match.
func RevokeDesktopWorkbenchKey(userID int, keyID string, presentedTokenID int) error {
	mapping, err := desktopWorkbenchMapping(userID, keyID)
	if err != nil {
		return err
	}
	if presentedTokenID != 0 && presentedTokenID != mapping.TokenId {
		return desktopErr(http.StatusForbidden, "WORKBENCH_KEY_MISMATCH", "", "a workbench key can only revoke itself")
	}
	if mapping.RevokedAt != 0 {
		return nil
	}
	return model.RevokeDesktopKey(mapping)
}

// DesktopWorkbenchTokenOwner resolves "sk-<key>" presented as a bearer on the
// revoke endpoint to (user id, token id) when it is a workbench key.
func DesktopWorkbenchTokenOwner(raw string) (int, int, bool) {
	key := strings.TrimPrefix(raw, "sk-")
	if key == "" || strings.HasPrefix(raw, desktopAccessTokenPrefix) {
		return 0, 0, false
	}
	token, err := model.FindWorkbenchTokenByKey(key)
	if err != nil {
		return 0, 0, false
	}
	return token.UserId, token.Id, true
}

// ---- static desktop configuration documents ----

// DesktopConfigDocument reads a JSON object from the env var named jsonEnv
// or from the file named by fileEnv. A missing document yields nil, nil.
func DesktopConfigDocument(jsonEnv, fileEnv string) (map[string]any, error) {
	raw := strings.TrimSpace(os.Getenv(jsonEnv))
	if raw == "" {
		if path := strings.TrimSpace(os.Getenv(fileEnv)); path != "" {
			data, err := os.ReadFile(path)
			if err != nil {
				return nil, err
			}
			raw = string(data)
		}
	}
	if raw == "" {
		return nil, nil
	}
	doc := map[string]any{}
	if err := common.UnmarshalJsonStr(raw, &doc); err != nil {
		return nil, err
	}
	return doc, nil
}

// DesktopStudioCatalogDocument returns the configured studio catalog reduced
// to what the gateway offers: Claude text models (client_kind studio_claude
// with protocol anthropic). Other platform_text entries and all image and
// video entries are dropped, so the client never asks for other key kinds.
// A missing catalog yields nil, nil.
func DesktopStudioCatalogDocument() (map[string]any, error) {
	doc, err := DesktopConfigDocument("DESKTOP_STUDIO_CATALOG", "DESKTOP_STUDIO_CATALOG_FILE")
	if err != nil || doc == nil {
		return doc, err
	}
	entries, _ := doc["platform_text"].([]any)
	claude := make([]any, 0, len(entries))
	claudeIDs := map[string]bool{}
	for _, raw := range entries {
		entry, ok := raw.(map[string]any)
		if !ok || entry["client_kind"] != DesktopClientKindStudioClaude || entry["protocol"] != "anthropic" {
			continue
		}
		claude = append(claude, entry)
		if id, ok := entry["id"].(string); ok {
			claudeIDs[id] = true
		}
	}
	image, _ := doc["image"].([]any)
	video, _ := doc["video"].([]any)
	if dropped := len(entries) - len(claude) + len(image) + len(video); dropped > 0 {
		common.SysLog(common.LogText("desktop studio catalog: ignored %d non-Claude entries", dropped))
	}
	doc["platform_text"] = claude
	doc["image"] = []any{}
	doc["video"] = []any{}
	if def, ok := doc["platform_text_default"].(string); ok && !claudeIDs[def] {
		delete(doc, "platform_text_default")
	}
	return doc, nil
}

func DesktopRFC3339(ts int64) string {
	return time.Unix(ts, 0).UTC().Format(time.RFC3339)
}
