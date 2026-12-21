package router

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/QuantumNous/new-api/common"
	"github.com/QuantumNous/new-api/constant"
	"github.com/QuantumNous/new-api/model"
	"github.com/QuantumNous/new-api/service"
	"github.com/QuantumNous/new-api/setting/operation_setting"
	"github.com/gin-gonic/gin"
	"github.com/glebarez/sqlite"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
	"gorm.io/gorm"
)

const desktopTestRedirect = "http://127.0.0.1:53682/callback"

var desktopRateLimitUserSeq atomic.Int64

func init() { desktopRateLimitUserSeq.Store(10000) }

type desktopTestEnv struct {
	t      *testing.T
	db     *gorm.DB
	engine *gin.Engine
}

type desktopTestResponse struct {
	Status int
	Header http.Header
	Body   map[string]any
	Raw    string
}

func (r desktopTestResponse) data() map[string]any {
	d, _ := r.Body["data"].(map[string]any)
	return d
}

func newDesktopTestEnv(t *testing.T) *desktopTestEnv {
	t.Helper()
	gin.SetMode(gin.TestMode)
	previous := struct {
		db, logDB        *gorm.DB
		redis            bool
		secret           string
		critical, global bool
	}{model.DB, model.LOG_DB, common.RedisEnabled, common.SessionSecret, common.CriticalRateLimitEnable, common.GlobalApiRateLimitEnable}
	t.Cleanup(func() {
		model.DB, model.LOG_DB = previous.db, previous.logDB
		common.RedisEnabled = previous.redis
		common.SessionSecret = previous.secret
		common.CriticalRateLimitEnable = previous.critical
		common.GlobalApiRateLimitEnable = previous.global
	})
	common.SetDatabaseTypes(common.DatabaseTypeSQLite, common.DatabaseTypeSQLite)
	common.RedisEnabled = false
	common.SessionSecret = "desktop-login-test-secret"
	common.CriticalRateLimitEnable = false
	common.GlobalApiRateLimitEnable = false

	dsn := fmt.Sprintf("file:%s?mode=memory&cache=shared", strings.ReplaceAll(t.Name(), "/", "_"))
	db, err := gorm.Open(sqlite.Open(dsn), &gorm.Config{})
	require.NoError(t, err)
	sqlDB, err := db.DB()
	require.NoError(t, err)
	sqlDB.SetMaxOpenConns(1)
	t.Cleanup(func() { _ = sqlDB.Close() })
	require.NoError(t, db.AutoMigrate(&model.User{}, &model.UserSession{}, &model.Token{}, &model.Ability{},
		&model.DesktopAuthCode{}, &model.DesktopSession{}, &model.DesktopKey{}))
	model.DB, model.LOG_DB = db, db

	engine := gin.New()
	SetApiRouter(engine)
	SetDesktopPageRouter(engine)
	return &desktopTestEnv{t: t, db: db, engine: engine}
}

func (e *desktopTestEnv) createUser(id int, quota int) *model.User {
	user := &model.User{
		Id: id, Username: fmt.Sprintf("desk%d", id), Password: "unused", Role: common.RoleCommonUser,
		Status: common.UserStatusEnabled, Group: "default", AuthVersion: 1, Quota: quota,
		Email: fmt.Sprintf("ada%d@example.test", id), AffCode: fmt.Sprintf("aff%d", id),
	}
	require.NoError(e.t, e.db.Create(user).Error)
	return user
}

func (e *desktopTestEnv) do(method, target, bearer string, body any) desktopTestResponse {
	var reader *bytes.Reader
	if body != nil {
		data, err := json.Marshal(body)
		require.NoError(e.t, err)
		reader = bytes.NewReader(data)
	} else {
		reader = bytes.NewReader(nil)
	}
	req := httptest.NewRequest(method, target, reader)
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if bearer != "" {
		req.Header.Set("Authorization", "Bearer "+bearer)
	}
	rec := httptest.NewRecorder()
	e.engine.ServeHTTP(rec, req)
	out := desktopTestResponse{Status: rec.Code, Header: rec.Header(), Raw: rec.Body.String()}
	_ = json.Unmarshal(rec.Body.Bytes(), &out.Body)
	return out
}

func desktopPKCE(seed string) (string, string) {
	verifier := strings.Repeat(seed, 43/len(seed)+1)[:43]
	sum := sha256.Sum256([]byte(verifier))
	return verifier, base64.RawURLEncoding.EncodeToString(sum[:])
}

func desktopAuthorizeBody(challenge string) map[string]any {
	return map[string]any{
		"client_id": "fluxgate-agent", "redirect_uri": desktopTestRedirect, "code_challenge": challenge,
		"code_challenge_method": "S256", "state": "state-123", "install_id_hash": strings.Repeat("ab", 32),
		"device_name": "Fluxgate Agent", "os": "windows", "app_version": "0.5.1",
	}
}

// approve drives the consent decision with a real dashboard login session and
// returns the authorization code from the redirect URL.
func (e *desktopTestEnv) approve(userID int, challenge string) string {
	bundle, err := service.CreateLoginSession(userID, "password", "127.0.0.1", "desktop-test")
	require.NoError(e.t, err)
	body := desktopAuthorizeBody(challenge)
	body["decision"] = "approve"
	resp := e.do(http.MethodPost, "/api/v1/desktop/authorize", bundle.AccessToken, body)
	require.Equal(e.t, http.StatusOK, resp.Status, resp.Raw)
	redirect, err := url.Parse(resp.data()["redirect_url"].(string))
	require.NoError(e.t, err)
	assert.Equal(e.t, "127.0.0.1:53682", redirect.Host)
	assert.Equal(e.t, "/callback", redirect.Path)
	assert.Equal(e.t, "state-123", redirect.Query().Get("state"))
	code := redirect.Query().Get("code")
	require.NotEmpty(e.t, code)
	return code
}

func (e *desktopTestEnv) exchange(code, verifier string) desktopTestResponse {
	return e.do(http.MethodPost, "/api/v1/desktop/token", "", map[string]any{
		"grant_type": "authorization_code", "client_id": "fluxgate-agent", "code": code,
		"code_verifier": verifier, "redirect_uri": desktopTestRedirect,
	})
}

func (e *desktopTestEnv) login(userID int) (string, string) {
	verifier, challenge := desktopPKCE("v")
	resp := e.exchange(e.approve(userID, challenge), verifier)
	require.Equal(e.t, http.StatusOK, resp.Status, resp.Raw)
	return resp.data()["access_token"].(string), resp.data()["refresh_token"].(string)
}

func TestDesktopPKCEAndRedirectValidation(t *testing.T) {
	// RFC 7636 appendix B test vector.
	assert.True(t, service.VerifyDesktopPKCE("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"))
	assert.False(t, service.VerifyDesktopPKCE("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXX", "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"))
	assert.False(t, service.VerifyDesktopPKCE("short", "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"))

	cases := map[string]bool{
		"http://127.0.0.1:53682/callback":       true,
		"http://127.0.0.1:1/callback":           true,
		"http://localhost:53682/callback":       false,
		"https://127.0.0.1:53682/callback":      false,
		"http://127.0.0.1/callback":             false,
		"http://127.0.0.1:53682/callback/":      false,
		"http://127.0.0.1:53682/other":          false,
		"http://127.0.0.1:53682/callback?x=1":   false,
		"http://u:p@127.0.0.1:53682/callback":   false,
		"http://127.0.0.1:053682/callback":      false,
		"http://127.0.0.1:70000/callback":       false,
		"http://127.0.0.1.evil.test:1/callback": false,
	}
	for uri, want := range cases {
		assert.Equal(t, want, service.ValidDesktopRedirectURI(uri), uri)
	}
}

func TestDesktopAuthorizePage(t *testing.T) {
	env := newDesktopTestEnv(t)
	_, challenge := desktopPKCE("p")
	query := url.Values{}
	for k, v := range desktopAuthorizeBody(challenge) {
		query.Set(k, v.(string))
	}

	ok := env.do(http.MethodGet, "/oauth/desktop/authorize?"+query.Encode(), "", nil)
	require.Equal(t, http.StatusOK, ok.Status)
	assert.Contains(t, ok.Header.Get("Content-Security-Policy"), "frame-ancestors 'none'")
	assert.Equal(t, "no-store", ok.Header.Get("Cache-Control"))
	assert.Contains(t, ok.Raw, "/api/user/auth/refresh")
	assert.Contains(t, ok.Raw, "/login?redirect=")

	badRedirect := url.Values{}
	for k, v := range query {
		badRedirect[k] = v
	}
	badRedirect.Set("redirect_uri", "http://evil.test:1/callback")
	resp := env.do(http.MethodGet, "/oauth/desktop/authorize?"+badRedirect.Encode(), "", nil)
	assert.Equal(t, http.StatusBadRequest, resp.Status, "an untrusted redirect_uri is shown, never redirected to")
	assert.Empty(t, resp.Header.Get("Location"))

	badClient := url.Values{}
	for k, v := range query {
		badClient[k] = v
	}
	badClient.Set("client_id", "someone-else")
	assert.Equal(t, http.StatusBadRequest, env.do(http.MethodGet, "/oauth/desktop/authorize?"+badClient.Encode(), "", nil).Status)

	plain := url.Values{}
	for k, v := range query {
		plain[k] = v
	}
	plain.Set("code_challenge_method", "plain")
	resp = env.do(http.MethodGet, "/oauth/desktop/authorize?"+plain.Encode(), "", nil)
	require.Equal(t, http.StatusFound, resp.Status)
	location, err := url.Parse(resp.Header.Get("Location"))
	require.NoError(t, err)
	assert.Equal(t, "invalid_request", location.Query().Get("error"))
	assert.Equal(t, "state-123", location.Query().Get("state"))

	body := desktopAuthorizeBody(challenge)
	body["decision"] = "approve"
	assert.Equal(t, http.StatusUnauthorized, env.do(http.MethodPost, "/api/v1/desktop/authorize", "", body).Status,
		"the decision endpoint requires a dashboard login")
}

func TestDesktopAuthorizationCodeExchange(t *testing.T) {
	env := newDesktopTestEnv(t)
	user := env.createUser(101, 1000)
	verifier, challenge := desktopPKCE("a")

	bundle, err := service.CreateLoginSession(user.Id, "password", "127.0.0.1", "deny")
	require.NoError(t, err)
	deny := desktopAuthorizeBody(challenge)
	deny["decision"] = "deny"
	resp := env.do(http.MethodPost, "/api/v1/desktop/authorize", bundle.AccessToken, deny)
	require.Equal(t, http.StatusOK, resp.Status)
	assert.Contains(t, resp.data()["redirect_url"], "error=access_denied")

	// A wrong verifier burns the code: it cannot be retried with the right one.
	code := env.approve(user.Id, challenge)
	wrongVerifier, _ := desktopPKCE("z")
	resp = env.exchange(code, wrongVerifier)
	assert.Equal(t, http.StatusBadRequest, resp.Status)
	assert.Equal(t, "invalid_grant", resp.Body["error"])
	assert.Equal(t, http.StatusBadRequest, env.exchange(code, verifier).Status)

	// redirect_uri and client_id must match the authorization request.
	code = env.approve(user.Id, challenge)
	resp = env.do(http.MethodPost, "/api/v1/desktop/token", "", map[string]any{
		"grant_type": "authorization_code", "client_id": "fluxgate-agent", "code": code,
		"code_verifier": verifier, "redirect_uri": "http://127.0.0.1:1/callback",
	})
	assert.Equal(t, http.StatusBadRequest, resp.Status)
	resp = env.do(http.MethodPost, "/api/v1/desktop/token", "", map[string]any{
		"grant_type": "authorization_code", "client_id": "other", "code": env.approve(user.Id, challenge),
		"code_verifier": verifier, "redirect_uri": desktopTestRedirect,
	})
	assert.Equal(t, "invalid_client", resp.Body["error"])

	// Expired codes are rejected.
	code = env.approve(user.Id, challenge)
	require.NoError(t, env.db.Model(&model.DesktopAuthCode{}).Where("1 = 1").Update("expires_at", common.GetTimestamp()-1).Error)
	assert.Equal(t, http.StatusBadRequest, env.exchange(code, verifier).Status)

	// Success: response shape the desktop client parses.
	code = env.approve(user.Id, challenge)
	resp = env.exchange(code, verifier)
	require.Equal(t, http.StatusOK, resp.Status, resp.Raw)
	data := resp.data()
	for _, field := range []string{"access_token", "refresh_token", "access_expires_at", "session_expires_at"} {
		assert.NotEmpty(t, data[field], field)
	}
	assert.Equal(t, map[string]any{"id": float64(101), "username": "desk101", "email": "a***@example.test", "avatar_url": nil}, data["user"])
	access := data["access_token"].(string)

	me := env.do(http.MethodGet, "/api/v1/desktop/me", access, nil)
	require.Equal(t, http.StatusOK, me.Status)
	assert.Equal(t, "desk101", me.data()["user"].(map[string]any)["username"])

	// Replaying a redeemed code fails and revokes the session it produced.
	assert.Equal(t, http.StatusBadRequest, env.exchange(code, verifier).Status)
	me = env.do(http.MethodGet, "/api/v1/desktop/me", access, nil)
	assert.Equal(t, http.StatusUnauthorized, me.Status)
	assert.Equal(t, "DESKTOP_SESSION_REVOKED", me.Body["reason"])

	assert.Equal(t, "DESKTOP_GRANT_UNSUPPORTED", env.do(http.MethodPost, "/api/v1/desktop/token", "", map[string]any{"grant_type": "handoff", "client_id": "fluxgate-agent"}).Body["reason"])
}

func TestDesktopRefreshDisabledOwner(t *testing.T) {
	for _, timing := range []string{"before_refresh", "before_rotation"} {
		t.Run(timing, func(t *testing.T) {
			env := newDesktopTestEnv(t)
			user := env.createUser(102, 1000)
			_, refresh := env.login(user.Id)
			var before model.DesktopSession
			require.NoError(t, env.db.First(&before).Error)
			disable := func(db *gorm.DB) error {
				return db.Model(&model.User{}).Where("id = ?", user.Id).UpdateColumn("status", common.UserStatusDisabled).Error
			}
			if timing == "before_rotation" {
				called := false
				require.NoError(t, env.db.Callback().Update().Before("gorm:update").Register("test:disable_owner", func(tx *gorm.DB) {
					if tx.Statement.Table == "desktop_sessions" {
						called = true
						tx.AddError(disable(tx.Session(&gorm.Session{NewDB: true})))
					}
				}))
				t.Cleanup(func() { assert.True(t, called) })
			} else {
				require.NoError(t, disable(env.db))
			}

			grant, err := service.RefreshDesktopSession("fluxgate-agent", refresh, "")
			var denied *service.DesktopError
			require.ErrorAs(t, err, &denied)
			assert.Equal(t, http.StatusUnauthorized, denied.Status)
			assert.Equal(t, "invalid_grant", denied.OAuthError)
			assert.Equal(t, "DESKTOP_SESSION_REVOKED", denied.Reason)
			require.Nil(t, grant)
			var after model.DesktopSession
			require.NoError(t, env.db.First(&after, before.Id).Error)
			assert.Equal(t, before, after)
		})
	}
}

func TestDesktopRefreshRotationAndRevocation(t *testing.T) {
	env := newDesktopTestEnv(t)
	user := env.createUser(102, 1000)
	access1, refresh1 := env.login(user.Id)

	refresh := func(token string) desktopTestResponse {
		return env.do(http.MethodPost, "/api/v1/desktop/token", "", map[string]any{"grant_type": "refresh_token", "client_id": "fluxgate-agent", "refresh_token": token})
	}
	resp := refresh(refresh1)
	require.Equal(t, http.StatusOK, resp.Status, resp.Raw)
	access2, refresh2 := resp.data()["access_token"].(string), resp.data()["refresh_token"].(string)
	assert.NotEqual(t, refresh1, refresh2)
	assert.Equal(t, http.StatusUnauthorized, env.do(http.MethodGet, "/api/v1/desktop/me", access1, nil).Status, "rotation retires the old access token")
	assert.Equal(t, http.StatusOK, env.do(http.MethodGet, "/api/v1/desktop/me", access2, nil).Status)

	// Reusing a rotated refresh token is a replay: 401 and the session ends.
	assert.Equal(t, http.StatusUnauthorized, refresh(refresh1).Status)
	assert.Equal(t, http.StatusUnauthorized, refresh(refresh2).Status)
	assert.Equal(t, http.StatusUnauthorized, env.do(http.MethodGet, "/api/v1/desktop/me", access2, nil).Status)

	// Expired access tokens and ended sessions.
	access3, refresh3 := env.login(user.Id)
	require.NoError(t, env.db.Model(&model.DesktopSession{}).Where("revoked_at = 0").Update("access_expires_at", common.GetTimestamp()-1).Error)
	resp = env.do(http.MethodGet, "/api/v1/desktop/me", access3, nil)
	assert.Equal(t, http.StatusUnauthorized, resp.Status)
	assert.Equal(t, "DESKTOP_TOKEN_EXPIRED", resp.Body["reason"])
	require.NoError(t, env.db.Model(&model.DesktopSession{}).Where("revoked_at = 0").Update("session_expires_at", common.GetTimestamp()-1).Error)
	assert.Equal(t, http.StatusUnauthorized, refresh(refresh3).Status)

	// Logout revokes; a credential change (auth version bump) revokes too.
	access4, _ := env.login(user.Id)
	assert.Equal(t, http.StatusOK, env.do(http.MethodPost, "/api/v1/desktop/revoke", access4, nil).Status)
	assert.Equal(t, http.StatusUnauthorized, env.do(http.MethodGet, "/api/v1/desktop/me", access4, nil).Status)
	access5, _ := env.login(user.Id)
	require.NoError(t, env.db.Model(&model.User{}).Where("id = ?", user.Id).Update("auth_version", 2).Error)
	assert.Equal(t, http.StatusUnauthorized, env.do(http.MethodGet, "/api/v1/desktop/me", access5, nil).Status)

	assert.Equal(t, http.StatusUnauthorized, env.do(http.MethodGet, "/api/v1/desktop/me", "fgd_at_bogus", nil).Status)
	assert.Equal(t, http.StatusUnauthorized, env.do(http.MethodGet, "/api/v1/desktop/me", "", nil).Status)
}

func TestDesktopKeysEnsure(t *testing.T) {
	env := newDesktopTestEnv(t)
	// The key limiter is process-wide; a fresh user id keeps -count=N runs apart.
	user := env.createUser(int(desktopRateLimitUserSeq.Add(1)), 1000)
	access, _ := env.login(user.Id)
	ensure := func(kind string) desktopTestResponse {
		return env.do(http.MethodPost, "/api/v1/desktop/keys/ensure", access, map[string]any{"client_kind": kind})
	}

	first := ensure("studio_claude")
	require.Equal(t, http.StatusOK, first.Status, first.Raw)
	key := first.data()["key"].(string)
	assert.True(t, strings.HasPrefix(key, "sk-"))
	assert.Equal(t, "studio_claude", first.data()["client_kind"])
	again := ensure("studio_claude")
	assert.Equal(t, key, again.data()["key"], "the same user, kind and install reuse one key")
	assert.Equal(t, first.data()["key_id"], again.data()["key_id"])

	var token model.Token
	require.NoError(t, env.db.Where(map[string]any{"user_id": user.Id, "name": "Fluxgate Agent (studio_claude)"}).First(&token).Error)
	assert.Equal(t, "sk-"+token.Key, key)
	assert.True(t, token.UnlimitedQuota)

	// Only Claude keys are offered; other kinds get 400 and no token.
	for _, kind := range []string{"studio", "studio_openai", "workbench", "admin", ""} {
		resp := ensure(kind)
		assert.Equal(t, http.StatusBadRequest, resp.Status, kind)
		assert.Equal(t, "DESKTOP_CLIENT_KIND_UNSUPPORTED", resp.Body["reason"], kind)
		assert.Equal(t, false, resp.Body["success"], kind)
	}
	var tokenCount int64
	require.NoError(t, env.db.Model(&model.Token{}).Where("user_id = ?", user.Id).Count(&tokenCount).Error)
	assert.Equal(t, int64(1), tokenCount)

	// A key the user deleted is recreated; one an admin disabled is not.
	require.NoError(t, token.Delete())
	recreated := ensure("studio_claude")
	require.Equal(t, http.StatusOK, recreated.Status)
	assert.NotEqual(t, key, recreated.data()["key"])
	require.NoError(t, env.db.Model(&model.Token{}).Where("name = ?", "Fluxgate Agent (studio_claude)").Update("status", common.TokenStatusDisabled).Error)
	resp := ensure("studio_claude")
	assert.Equal(t, http.StatusConflict, resp.Status)
	assert.Equal(t, "DESKTOP_KEY_UNAVAILABLE", resp.Body["reason"])
	require.NoError(t, env.db.Model(&model.Token{}).Where("name = ?", "Fluxgate Agent (studio_claude)").Update("status", common.TokenStatusEnabled).Error)

	// No quota or a disabled account: 409 DESKTOP_KEY_UNAVAILABLE.
	require.NoError(t, env.db.Model(&model.User{}).Where("id = ?", user.Id).Update("quota", 0).Error)
	resp = ensure("studio_claude")
	assert.Equal(t, http.StatusConflict, resp.Status)
	assert.Equal(t, "DESKTOP_KEY_UNAVAILABLE", resp.Body["reason"])
	require.NoError(t, env.db.Model(&model.User{}).Where("id = ?", user.Id).Updates(map[string]any{"quota": 1000, "status": common.UserStatusDisabled}).Error)
	assert.Equal(t, http.StatusConflict, ensure("studio_claude").Status)

	assert.Equal(t, http.StatusUnauthorized, env.do(http.MethodPost, "/api/v1/desktop/keys/ensure", "fgd_at_bogus", map[string]any{"client_kind": "studio_claude"}).Status)
}

// Mappings of kinds the gateway no longer issues (studio, studio_openai) stay
// in desktop_keys and must not interfere with the studio_claude key.
func TestDesktopKeysEnsureIgnoresRemovedKinds(t *testing.T) {
	env := newDesktopTestEnv(t)
	user := env.createUser(int(desktopRateLimitUserSeq.Add(1)), 1000)
	access, _ := env.login(user.Id)
	var session model.DesktopSession
	require.NoError(t, env.db.Where("user_id = ?", user.Id).First(&session).Error)
	now := common.GetTimestamp()
	for i, kind := range []string{"studio", "studio_openai"} {
		legacy := &model.Token{UserId: user.Id, Name: "Fluxgate Agent (" + kind + ")", Key: strings.Repeat(string(rune('p'+i)), 48), Status: common.TokenStatusEnabled, CreatedTime: now, AccessedTime: now, ExpiredTime: -1, UnlimitedQuota: true}
		require.NoError(t, env.db.Create(legacy).Error)
		require.NoError(t, env.db.Create(&model.DesktopKey{UserId: user.Id, ClientKind: kind, InstallIdHash: session.InstallIdHash, TokenId: legacy.Id, CreatedAt: now, UpdatedAt: now}).Error)
	}

	resp := env.do(http.MethodPost, "/api/v1/desktop/keys/ensure", access, map[string]any{"client_kind": "studio_claude"})
	require.Equal(t, http.StatusOK, resp.Status, resp.Raw)
	again := env.do(http.MethodPost, "/api/v1/desktop/keys/ensure", access, map[string]any{"client_kind": "studio_claude"})
	assert.Equal(t, resp.data()["key"], again.data()["key"])
	var mappings int64
	require.NoError(t, env.db.Model(&model.DesktopKey{}).Where("user_id = ?", user.Id).Count(&mappings).Error)
	assert.Equal(t, int64(3), mappings, "legacy mappings are left in place")
	assert.Equal(t, http.StatusBadRequest, env.do(http.MethodPost, "/api/v1/desktop/keys/ensure", access, map[string]any{"client_kind": "studio_openai"}).Status)
}

func TestDesktopKeysEnsureRateLimit(t *testing.T) {
	t.Setenv("DESKTOP_KEY_RATE_LIMIT", "2")
	t.Setenv("DESKTOP_KEY_RATE_LIMIT_DURATION", "60")
	env := newDesktopTestEnv(t)
	// The limiter is process-wide; a fresh user id keeps -count=N runs apart.
	user := env.createUser(int(desktopRateLimitUserSeq.Add(1)), 1000)
	access, _ := env.login(user.Id)
	for range 2 {
		require.Equal(t, http.StatusOK, env.do(http.MethodPost, "/api/v1/desktop/keys/ensure", access, map[string]any{"client_kind": "studio_claude"}).Status)
	}
	resp := env.do(http.MethodPost, "/api/v1/desktop/keys/ensure", access, map[string]any{"client_kind": "studio_claude"})
	assert.Equal(t, http.StatusTooManyRequests, resp.Status)
	assert.Equal(t, "60", resp.Header.Get("Retry-After"))
}

// desktopAnonymousPost sends an unauthenticated POST from clientIP (honored
// through X-Forwarded-For by the test engine's default trusted proxies).
func (e *desktopTestEnv) desktopAnonymousPost(target, clientIP string, body []byte) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodPost, target, bytes.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Forwarded-For", clientIP)
	rec := httptest.NewRecorder()
	e.engine.ServeHTTP(rec, req)
	return rec
}

func TestDesktopTokenRateLimitHasItsOwnBucket(t *testing.T) {
	env := newDesktopTestEnv(t)
	previousNum := common.CriticalRateLimitNum
	t.Cleanup(func() { common.CriticalRateLimitNum = previousNum })
	common.CriticalRateLimitEnable = true
	common.CriticalRateLimitNum = 2
	env.engine = gin.New()
	SetApiRouter(env.engine)

	// The in-memory limiter is process-wide; a fresh address keeps -count=N runs apart.
	clientIP := fmt.Sprintf("198.51.100.%d", desktopRateLimitUserSeq.Add(1)%250+1)
	refreshBody := []byte(`{"grant_type":"refresh_token","client_id":"fluxgate-agent","refresh_token":"fgd_rt_unknown"}`)

	// Use up the shared critical bucket (web console refresh) from this address.
	for range 2 {
		rec := env.desktopAnonymousPost("/api/user/auth/refresh", clientIP, nil)
		require.NotEqual(t, http.StatusTooManyRequests, rec.Code)
	}
	require.Equal(t, http.StatusTooManyRequests, env.desktopAnonymousPost("/api/user/auth/refresh", clientIP, nil).Code)

	// The desktop token endpoint still answers, from its own bucket.
	for range 2 {
		rec := env.desktopAnonymousPost("/api/v1/desktop/token", clientIP, refreshBody)
		require.Equal(t, http.StatusUnauthorized, rec.Code, rec.Body.String())
		assert.Contains(t, rec.Body.String(), "DESKTOP_SESSION_REVOKED")
	}
	// The workbench revoke endpoint shares the desktop bucket, which is now spent.
	rec := env.desktopAnonymousPost("/api/v1/desktop/workbench/keys/revoke", clientIP, []byte(`{"key_id":"1"}`))
	assert.Equal(t, http.StatusTooManyRequests, rec.Code)
	assert.Equal(t, fmt.Sprint(common.CriticalRateLimitDuration), rec.Header().Get("Retry-After"))
	assert.Equal(t, http.StatusTooManyRequests, env.desktopAnonymousPost("/api/v1/desktop/token", clientIP, refreshBody).Code)
}

func TestDesktopAnonymousRoutesCapRequestBody(t *testing.T) {
	env := newDesktopTestEnv(t)
	previousLimit := constant.AnonymousRequestBodyLimitKB
	t.Cleanup(func() { constant.AnonymousRequestBodyLimitKB = previousLimit })
	constant.AnonymousRequestBodyLimitKB = 1

	oversized := []byte(`{"grant_type":"refresh_token","client_id":"fluxgate-agent","refresh_token":"fgd_rt_` + strings.Repeat("a", 2048) + `"}`)
	for _, target := range []string{"/api/v1/desktop/token", "/api/v1/desktop/workbench/keys/revoke"} {
		rec := env.desktopAnonymousPost(target, "203.0.113.7", oversized)
		assert.Equal(t, http.StatusRequestEntityTooLarge, rec.Code, target)
	}

	// A normal-sized request still reaches the handler and gets its usual answer.
	verifier, challenge := desktopPKCE("w")
	user := env.createUser(108, 1000)
	resp := env.exchange(env.approve(user.Id, challenge), verifier)
	require.Equal(t, http.StatusOK, resp.Status, resp.Raw)
	assert.NotEmpty(t, resp.data()["access_token"])
}

func TestDesktopWorkbenchKeys(t *testing.T) {
	env := newDesktopTestEnv(t)
	user := env.createUser(int(desktopRateLimitUserSeq.Add(1)), 1000)
	access, _ := env.login(user.Id)
	issueBody := map[string]any{"purpose": "model_gateway", "audience": "fluxgate-gateway:workbench", "install_id": strings.Repeat("c", 32), "client": "fluxgate-agent-workbench", "ttl_seconds": 43200}

	resp := env.do(http.MethodPost, "/api/v1/desktop/workbench/keys", access, issueBody)
	require.Equal(t, http.StatusOK, resp.Status, resp.Raw)
	grant := resp.data()
	assert.Equal(t, float64(user.Id), grant["user_id"])
	assert.Equal(t, "model_gateway", grant["purpose"])
	assert.Equal(t, "fluxgate-gateway:workbench", grant["audience"])
	for _, field := range []string{"key", "key_id", "expires_at", "renew_after", "issued_at"} {
		assert.NotEmpty(t, grant[field], field)
	}
	key, keyID := grant["key"].(string), grant["key_id"].(string)

	renew := env.do(http.MethodPost, "/api/v1/desktop/workbench/keys/renew", access, map[string]any{"key_id": keyID})
	require.Equal(t, http.StatusOK, renew.Status, renew.Raw)
	assert.NotEmpty(t, renew.data()["expires_at"])

	wrongAudience := map[string]any{"purpose": "model_gateway", "audience": "other", "install_id": strings.Repeat("c", 32)}
	assert.Equal(t, http.StatusBadRequest, env.do(http.MethodPost, "/api/v1/desktop/workbench/keys", access, wrongAudience).Status)

	// The workbench key revokes itself without a desktop session.
	assert.Equal(t, http.StatusOK, env.do(http.MethodPost, "/api/v1/desktop/workbench/keys/revoke", key, map[string]any{"key_id": keyID, "reason": "sign_out"}).Status)
	resp = env.do(http.MethodPost, "/api/v1/desktop/workbench/keys/renew", access, map[string]any{"key_id": keyID})
	assert.Equal(t, http.StatusForbidden, resp.Status)
	assert.Equal(t, "WORKBENCH_KEY_REVOKED", resp.Body["reason"])

	// Re-issuing replaces the installation's key; an expired key reports so.
	resp = env.do(http.MethodPost, "/api/v1/desktop/workbench/keys", access, issueBody)
	require.Equal(t, http.StatusOK, resp.Status, resp.Raw)
	newID := resp.data()["key_id"].(string)
	require.NoError(t, env.db.Model(&model.Token{}).Where("id = ?", newID).Update("expired_time", common.GetTimestamp()-1).Error)
	resp = env.do(http.MethodPost, "/api/v1/desktop/workbench/keys/renew", access, map[string]any{"key_id": newID})
	assert.Equal(t, http.StatusGone, resp.Status)
	assert.Equal(t, "WORKBENCH_KEY_EXPIRED", resp.Body["reason"])
	assert.Equal(t, http.StatusNotFound, env.do(http.MethodPost, "/api/v1/desktop/workbench/keys/renew", access, map[string]any{"key_id": "999999"}).Status)
}

func TestDesktopCatalogAndOverview(t *testing.T) {
	env := newDesktopTestEnv(t)
	user := env.createUser(106, 1000)
	access, _ := env.login(user.Id)

	resp := env.do(http.MethodGet, "/api/v1/desktop/studio/catalog", access, nil)
	require.Equal(t, http.StatusOK, resp.Status)
	assert.Equal(t, false, resp.data()["enabled"], "no catalog configured disables platform features")
	assert.NotEmpty(t, resp.data()["version"])

	// Only Claude text entries survive; other kinds and media are dropped.
	t.Setenv("DESKTOP_STUDIO_CATALOG", `{"version":"7","enabled":true,"platform_text_enabled":true,"platform_text_default":"g",
		"image":[{"id":"img","client_kind":"studio"}],"video":[{"id":"vid","client_kind":"studio"}],
		"platform_text":[{"id":"c","protocol":"anthropic","client_kind":"studio_claude","model":"claude-x"},
			{"id":"g","protocol":"openai","client_kind":"studio_openai","model":"gpt-x"},
			{"id":"mixed","protocol":"openai","client_kind":"studio_claude","model":"claude-y"},"junk"]}`)
	resp = env.do(http.MethodGet, "/api/v1/desktop/studio/catalog", access, nil)
	require.Equal(t, http.StatusOK, resp.Status, resp.Raw)
	catalog := resp.data()
	assert.Equal(t, "7", catalog["version"])
	assert.Equal(t, []any{map[string]any{"id": "c", "protocol": "anthropic", "client_kind": "studio_claude", "model": "claude-x"}}, catalog["platform_text"])
	assert.Equal(t, []any{}, catalog["image"])
	assert.Equal(t, []any{}, catalog["video"])
	assert.NotContains(t, catalog, "platform_text_default", "a default that points at a dropped entry is removed")
	assert.NotEmpty(t, catalog["gateway_base_url"])

	resp = env.do(http.MethodGet, "/api/v1/desktop/studio/overview", access, nil)
	require.Equal(t, http.StatusOK, resp.Status)
	assert.Equal(t, "USD", resp.data()["balance"].(map[string]any)["currency"])
	assert.Equal(t, http.StatusUnauthorized, env.do(http.MethodGet, "/api/v1/desktop/studio/catalog", "", nil).Status)
	assert.Equal(t, http.StatusOK, env.do(http.MethodGet, "/api/v1/settings/public", "", nil).Status)
}

func TestDesktopUsage(t *testing.T) {
	env := newDesktopTestEnv(t)
	require.NoError(t, model.LOG_DB.AutoMigrate(&model.Log{}))
	user := env.createUser(401, 5000)
	other := env.createUser(402, 5000)
	access, _ := env.login(user.Id)
	otherAccess, _ := env.login(other.Id)

	now := time.Now().Unix()
	quota := int(common.QuotaPerUnit)
	const studioName = "Fluxgate Agent (studio_claude)"
	require.NoError(t, model.LOG_DB.Create(&[]model.Log{
		{UserId: user.Id, Type: model.LogTypeConsume, CreatedAt: now - 40*24*3600,
			ModelName: "old", Quota: 8 * quota},
		{UserId: user.Id, Type: model.LogTypeConsume, CreatedAt: now - 36*3600,
			TokenName: studioName, ModelName: "claude", Quota: quota, PromptTokens: 11, CompletionTokens: 3},
		{UserId: user.Id, Type: model.LogTypeConsume, CreatedAt: now,
			ModelName: "claude", Quota: 2 * quota, PromptTokens: 13, CompletionTokens: 4,
			Other: `{"billing_source":"subscription","admin_info":{"example":"internal"}}`},
		{UserId: user.Id, Type: model.LogTypeTopup, CreatedAt: now, Quota: 9 * quota},
		{UserId: other.Id, Type: model.LogTypeConsume, CreatedAt: now, ModelName: "private", Quota: 10 * quota},
	}).Error)

	const prefix = "/api/v1/desktop/usage/"
	me := env.do(http.MethodGet, "/api/v1/desktop/me", access, nil)
	require.Equal(t, http.StatusOK, me.Status, me.Raw)
	signedIn := env.do(http.MethodGet, prefix+"summary", access, nil)
	require.Equal(t, http.StatusOK, signedIn.Status, signedIn.Raw)
	for _, endpoint := range []string{"summary", "trend", "models", "logs"} {
		response := env.do(http.MethodGet, prefix+endpoint, "", nil)
		require.Equal(t, http.StatusUnauthorized, response.Status, response.Raw)
		assert.Equal(t, "DESKTOP_TOKEN_MISSING", response.Body["reason"])
	}
	call := func(path string) desktopTestResponse {
		response := env.do(http.MethodGet, prefix+path, access, nil)
		require.Equal(t, http.StatusOK, response.Status, response.Raw)
		assert.Equal(t, true, response.Body["success"])
		assert.Equal(t, "no-store", response.Header.Get("Cache-Control"))
		return response
	}
	summary := call("summary?range=7d").data()
	assert.Equal(t, float64(2), summary["requests"])
	assert.Equal(t, float64(24), summary["input_tokens"])
	assert.Equal(t, float64(7), summary["output_tokens"])
	assert.InDelta(t, operation_setting.USDExchangeRate, summary["balance_cost"], 0.000001)
	assert.InDelta(t, 3*operation_setting.USDExchangeRate, summary["cost"], 0.000001)

	trend := call("trend?range=7d").Body["data"].([]any)
	require.Len(t, trend, 2)
	assert.Less(t, trend[0].(map[string]any)["date"].(string), trend[1].(map[string]any)["date"].(string))
	assert.Equal(t, float64(0), trend[1].(map[string]any)["balance_cost"])

	models := call("models?range=30d").Body["data"].([]any)
	require.Len(t, models, 1)
	assert.Equal(t, "claude", models[0].(map[string]any)["model"])
	assert.Equal(t, float64(2), models[0].(map[string]any)["requests"])

	logs := call("logs?page=1&page_size=1")
	first := logs.data()["items"].([]any)
	require.Len(t, first, 1)
	assert.Equal(t, float64(3), logs.data()["total"])
	assert.Equal(t, float64(1), first[0].(map[string]any)["billing_type"])
	assert.Equal(t, service.DesktopRFC3339(now), first[0].(map[string]any)["created_at"])
	assert.NotContains(t, logs.Raw, "admin_info")
	assert.NotContains(t, logs.Raw, "private")

	studio := call("logs?client_kind=studio").data()["items"].([]any)
	require.Len(t, studio, 1)
	assert.Equal(t, "studio", studio[0].(map[string]any)["client_kind"])
	assert.Equal(t, float64(11), studio[0].(map[string]any)["input_tokens"])
	empty := call("logs?client_kind=studio&page=2&page_size=1")
	assert.Equal(t, []any{}, empty.data()["items"])

	isolated := env.do(http.MethodGet, prefix+"models", otherAccess, nil)
	require.Equal(t, http.StatusOK, isolated.Status, isolated.Raw)
	require.Len(t, isolated.Body["data"], 1)
	assert.Equal(t, "private", isolated.Body["data"].([]any)[0].(map[string]any)["model"])

	for _, path := range []string{"summary?range=year", "trend?range=today", "models?range=week", "logs?page_size=101", "logs?page=10000001", "logs?client_kind=unknown"} {
		response := env.do(http.MethodGet, prefix+path, access, nil)
		assert.Equal(t, http.StatusBadRequest, response.Status, "%s: %s", path, response.Raw)
	}
}
