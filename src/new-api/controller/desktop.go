package controller

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"html/template"
	"net/http"
	"strings"

	"github.com/QuantumNous/new-api/common"
	"github.com/QuantumNous/new-api/middleware"
	"github.com/QuantumNous/new-api/model"
	"github.com/QuantumNous/new-api/service"
	"github.com/QuantumNous/new-api/setting/operation_setting"
	"github.com/QuantumNous/new-api/setting/system_setting"
	"github.com/gin-gonic/gin"
)

// Desktop login and key endpoints for the Fluxgate Agent desktop app. The
// contract (shapes, status codes, reason codes) is fixed by the desktop
// client; see docs/DESKTOP-LOGIN.md at the repository root.

func desktopUserJSON(user *model.UserBase) gin.H {
	return gin.H{
		"id":         user.Id,
		"username":   user.Username,
		"email":      service.MaskDesktopEmail(user.Email),
		"avatar_url": nil,
	}
}

func desktopAuthorizeRequestFromQuery(c *gin.Context) *service.DesktopAuthorizeRequest {
	return &service.DesktopAuthorizeRequest{
		ClientID:            c.Query("client_id"),
		RedirectURI:         c.Query("redirect_uri"),
		CodeChallenge:       c.Query("code_challenge"),
		CodeChallengeMethod: c.Query("code_challenge_method"),
		State:               c.Query("state"),
		InstallIDHash:       c.Query("install_id_hash"),
		DeviceName:          c.Query("device_name"),
		OS:                  c.Query("os"),
		AppVersion:          c.Query("app_version"),
	}
}

func setDesktopPageHeaders(c *gin.Context, nonce string) {
	c.Header("Cache-Control", "no-store")
	c.Header("X-Frame-Options", "DENY")
	c.Header("X-Content-Type-Options", "nosniff")
	c.Header("Referrer-Policy", "no-referrer")
	c.Header("Content-Security-Policy", "default-src 'none'; script-src 'nonce-"+nonce+"'; style-src 'nonce-"+nonce+"'; connect-src 'self'; img-src 'self' data:; form-action 'none'; frame-ancestors 'none'; base-uri 'none'")
}

// DesktopAuthorizePage serves GET /oauth/desktop/authorize: a server-rendered
// consent page. Its script restores the web console session through the
// refresh cookie, sends signed-out users to /login?redirect=<this page>, and
// posts the decision to POST /api/v1/desktop/authorize.
func DesktopAuthorizePage(c *gin.Context) {
	req := desktopAuthorizeRequestFromQuery(c)
	nonceBytes := make([]byte, 18)
	_, _ = rand.Read(nonceBytes)
	nonce := base64.RawStdEncoding.EncodeToString(nonceBytes)
	setDesktopPageHeaders(c, nonce)
	if err := req.ValidateClient(); err != nil {
		c.Status(http.StatusBadRequest)
		renderDesktopPage(c, desktopPageData{Nonce: nonce, Error: err.Error()})
		return
	}
	if err := req.ValidateParams(); err != nil {
		c.Redirect(http.StatusFound, service.DesktopRedirect(req.RedirectURI, req.State, map[string]string{"error": "invalid_request", "error_description": err.Error()}))
		return
	}
	c.Status(http.StatusOK)
	renderDesktopPage(c, desktopPageData{Nonce: nonce, Request: req, SystemName: common.SystemName})
}

type desktopAuthorizeDecision struct {
	service.DesktopAuthorizeRequest
	Decision string `json:"decision"`
}

// DesktopAuthorizeDecide serves POST /api/v1/desktop/authorize for the
// consent page. It requires a browser login session (personal access tokens
// are rejected) and answers {data:{redirect_url}}.
func DesktopAuthorizeDecide(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	var body desktopAuthorizeDecision
	if err := common.DecodeJson(c.Request.Body, &body); err != nil {
		middleware.WriteDesktopError(c, &service.DesktopError{Status: http.StatusBadRequest, Reason: "DESKTOP_REQUEST_INVALID", Message: "invalid request body"})
		return
	}
	req := &body.DesktopAuthorizeRequest
	if err := req.ValidateClient(); err != nil {
		middleware.WriteDesktopError(c, &service.DesktopError{Status: http.StatusBadRequest, Reason: "DESKTOP_CLIENT_INVALID", Message: err.Error()})
		return
	}
	if err := req.ValidateParams(); err != nil {
		common.ApiSuccess(c, gin.H{"redirect_url": service.DesktopRedirect(req.RedirectURI, req.State, map[string]string{"error": "invalid_request", "error_description": err.Error()})})
		return
	}
	if body.Decision != "approve" {
		common.ApiSuccess(c, gin.H{"redirect_url": service.DesktopRedirect(req.RedirectURI, req.State, map[string]string{"error": "access_denied"})})
		return
	}
	identity, ok := middleware.GetSessionAuthIdentity(c)
	if !ok {
		middleware.WriteDesktopError(c, &service.DesktopError{Status: http.StatusForbidden, Reason: "AUTH_SESSION_REQUIRED", Message: "a dashboard login session is required"})
		return
	}
	code, err := service.IssueDesktopAuthCode(identity.UserID, req)
	if err != nil {
		middleware.WriteDesktopError(c, err)
		return
	}
	common.ApiSuccess(c, gin.H{"redirect_url": service.DesktopRedirect(req.RedirectURI, req.State, map[string]string{"code": code})})
}

type desktopTokenRequest struct {
	GrantType    string `json:"grant_type" form:"grant_type"`
	ClientID     string `json:"client_id" form:"client_id"`
	Code         string `json:"code" form:"code"`
	CodeVerifier string `json:"code_verifier" form:"code_verifier"`
	RedirectURI  string `json:"redirect_uri" form:"redirect_uri"`
	RefreshToken string `json:"refresh_token" form:"refresh_token"`
}

// DesktopToken serves POST /api/v1/desktop/token (authorization_code with
// PKCE, refresh_token with rotation). JSON and form bodies are accepted.
func DesktopToken(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	c.Header("Pragma", "no-cache")
	var req desktopTokenRequest
	var err error
	if strings.HasPrefix(c.ContentType(), "application/x-www-form-urlencoded") {
		err = c.ShouldBind(&req)
	} else {
		err = common.DecodeJson(c.Request.Body, &req)
	}
	if err != nil {
		middleware.WriteDesktopError(c, &service.DesktopError{Status: http.StatusBadRequest, Reason: "DESKTOP_REQUEST_INVALID", OAuthError: "invalid_request", Message: "invalid request body"})
		return
	}
	if !service.DesktopClientAllowed(req.ClientID) {
		middleware.WriteDesktopError(c, &service.DesktopError{Status: http.StatusBadRequest, Reason: "DESKTOP_CLIENT_INVALID", OAuthError: "invalid_client", Message: "unknown client_id"})
		return
	}
	var grant *service.DesktopTokenGrant
	switch req.GrantType {
	case "authorization_code":
		grant, err = service.ExchangeDesktopAuthCode(req.ClientID, req.Code, req.CodeVerifier, req.RedirectURI, c.ClientIP())
	case "refresh_token":
		grant, err = service.RefreshDesktopSession(req.ClientID, req.RefreshToken, c.ClientIP())
	default:
		err = &service.DesktopError{Status: http.StatusBadRequest, Reason: "DESKTOP_GRANT_UNSUPPORTED", OAuthError: "unsupported_grant_type", Message: "grant_type is not supported"}
	}
	if err != nil {
		middleware.WriteDesktopError(c, err)
		return
	}
	common.ApiSuccess(c, gin.H{
		"access_token":       grant.AccessToken,
		"refresh_token":      grant.RefreshToken,
		"token_type":         "Bearer",
		"expires_in":         grant.AccessExpiresAt - common.GetTimestamp(),
		"access_expires_at":  service.DesktopRFC3339(grant.AccessExpiresAt),
		"session_expires_at": service.DesktopRFC3339(grant.SessionExpiresAt),
		"user":               desktopUserJSON(grant.User),
	})
}

// DesktopMe serves GET /api/v1/desktop/me.
func DesktopMe(c *gin.Context) {
	_, user := middleware.DesktopSessionFromContext(c)
	common.ApiSuccess(c, gin.H{"user": desktopUserJSON(user)})
}

// DesktopRevoke serves POST /api/v1/desktop/revoke (sign-out): it ends the
// desktop session behind the presented access token.
func DesktopRevoke(c *gin.Context) {
	session, _ := middleware.DesktopSessionFromContext(c)
	if err := model.RevokeDesktopSession(session.Id, "logout"); err != nil {
		middleware.WriteDesktopError(c, err)
		return
	}
	common.ApiSuccess(c, gin.H{"ok": true})
}

// DesktopEnsureKey serves POST /api/v1/desktop/keys/ensure.
func DesktopEnsureKey(c *gin.Context) {
	session, user := middleware.DesktopSessionFromContext(c)
	var body struct {
		ClientKind string `json:"client_kind"`
	}
	if err := common.DecodeJson(c.Request.Body, &body); err != nil {
		middleware.WriteDesktopError(c, &service.DesktopError{Status: http.StatusBadRequest, Reason: "DESKTOP_REQUEST_INVALID", Message: "invalid request body"})
		return
	}
	if body.ClientKind != service.DesktopClientKindStudioClaude {
		middleware.WriteDesktopError(c, &service.DesktopError{Status: http.StatusBadRequest, Reason: "DESKTOP_CLIENT_KIND_UNSUPPORTED", Message: "only client_kind studio_claude is offered"})
		return
	}
	issued, err := service.EnsureDesktopKey(user, session.InstallIdHash)
	if err != nil {
		middleware.WriteDesktopError(c, err)
		return
	}
	common.ApiSuccess(c, gin.H{"key": issued.Key, "key_id": issued.KeyID, "client_kind": service.DesktopClientKindStudioClaude})
}

// DesktopStudioCatalog serves GET /api/v1/desktop/studio/catalog from the
// DESKTOP_STUDIO_CATALOG (JSON) or DESKTOP_STUDIO_CATALOG_FILE document,
// reduced to Claude text entries. With no document configured the platform
// features are reported disabled.
func DesktopStudioCatalog(c *gin.Context) {
	doc, err := service.DesktopStudioCatalogDocument()
	if err != nil {
		middleware.WriteDesktopError(c, err)
		return
	}
	if doc == nil {
		doc = map[string]any{"enabled": false, "platform_text_enabled": false, "image": []any{}, "video": []any{}, "platform_text": []any{}}
	}
	if _, ok := doc["gateway_base_url"]; !ok {
		doc["gateway_base_url"] = strings.TrimRight(system_setting.ServerAddress, "/")
	}
	if _, ok := doc["version"]; !ok {
		data, err := common.Marshal(doc)
		if err != nil {
			middleware.WriteDesktopError(c, err)
			return
		}
		sum := sha256.Sum256(data)
		doc["version"] = hex.EncodeToString(sum[:8])
	}
	common.ApiSuccess(c, doc)
}

// DesktopStudioOverview serves GET /api/v1/desktop/studio/overview with the
// account balance in the site's display currency.
func DesktopStudioOverview(c *gin.Context) {
	_, user := middleware.DesktopSessionFromContext(c)
	available := float64(user.Quota) / common.QuotaPerUnit
	currency := "USD"
	if operation_setting.IsCNYDisplay() {
		available *= operation_setting.USDExchangeRate
		currency = "CNY"
	}
	common.ApiSuccess(c, gin.H{
		"as_of":   service.DesktopRFC3339(common.GetTimestamp()),
		"balance": gin.H{"available": available, "currency": currency, "quota": user.Quota},
	})
}

// DesktopPublicSettings serves GET /api/v1/settings/public (support contacts
// and reachability probe) from DESKTOP_PUBLIC_SETTINGS / _FILE.
func DesktopPublicSettings(c *gin.Context) {
	doc, err := service.DesktopConfigDocument("DESKTOP_PUBLIC_SETTINGS", "DESKTOP_PUBLIC_SETTINGS_FILE")
	if err != nil {
		middleware.WriteDesktopError(c, err)
		return
	}
	if doc == nil {
		doc = map[string]any{"support_contacts": []any{}}
	}
	common.ApiSuccess(c, doc)
}

func desktopWorkbenchGrantJSON(user *model.UserBase, issued *service.DesktopIssuedKey) gin.H {
	renewAfter := issued.IssuedAt + (issued.ExpiresAt-issued.IssuedAt)*2/3
	models := []gin.H{}
	for _, name := range model.GetGroupEnabledModels(user.Group) {
		models = append(models, gin.H{"id": name})
	}
	return gin.H{
		"key":         issued.Key,
		"key_id":      issued.KeyID,
		"user_id":     user.Id,
		"purpose":     service.DesktopWorkbenchPurpose,
		"audience":    service.DesktopWorkbenchAudience,
		"group":       user.Group,
		"issued_at":   service.DesktopRFC3339(issued.IssuedAt),
		"expires_at":  service.DesktopRFC3339(issued.ExpiresAt),
		"renew_after": service.DesktopRFC3339(renewAfter),
		"models":      models,
	}
}

// DesktopWorkbenchIssue serves POST /api/v1/desktop/workbench/keys.
func DesktopWorkbenchIssue(c *gin.Context) {
	_, user := middleware.DesktopSessionFromContext(c)
	var req service.DesktopWorkbenchIssueRequest
	if err := common.DecodeJson(c.Request.Body, &req); err != nil {
		middleware.WriteDesktopError(c, &service.DesktopError{Status: http.StatusBadRequest, Reason: "DESKTOP_REQUEST_INVALID", Message: "invalid request body"})
		return
	}
	issued, err := service.IssueDesktopWorkbenchKey(user, &req)
	if err != nil {
		middleware.WriteDesktopError(c, err)
		return
	}
	common.ApiSuccess(c, desktopWorkbenchGrantJSON(user, issued))
}

// DesktopWorkbenchRenew serves POST /api/v1/desktop/workbench/keys/renew.
func DesktopWorkbenchRenew(c *gin.Context) {
	_, user := middleware.DesktopSessionFromContext(c)
	var body struct {
		KeyID string `json:"key_id"`
	}
	if err := common.DecodeJson(c.Request.Body, &body); err != nil {
		middleware.WriteDesktopError(c, &service.DesktopError{Status: http.StatusBadRequest, Reason: "DESKTOP_REQUEST_INVALID", Message: "invalid request body"})
		return
	}
	issued, err := service.RenewDesktopWorkbenchKey(user, body.KeyID)
	if err != nil {
		middleware.WriteDesktopError(c, err)
		return
	}
	renewAfter := issued.IssuedAt + (issued.ExpiresAt-issued.IssuedAt)*2/3
	common.ApiSuccess(c, gin.H{
		"key_id":      issued.KeyID,
		"expires_at":  service.DesktopRFC3339(issued.ExpiresAt),
		"renew_after": service.DesktopRFC3339(renewAfter),
	})
}

// DesktopWorkbenchRevoke serves POST /api/v1/desktop/workbench/keys/revoke.
// The bearer is either the workbench key itself (usable after sign-out) or a
// desktop access token.
func DesktopWorkbenchRevoke(c *gin.Context) {
	c.Header("Cache-Control", "no-store")
	var body struct {
		KeyID  string `json:"key_id"`
		Reason string `json:"reason"`
	}
	if err := common.DecodeJson(c.Request.Body, &body); err != nil {
		middleware.WriteDesktopError(c, &service.DesktopError{Status: http.StatusBadRequest, Reason: "DESKTOP_REQUEST_INVALID", Message: "invalid request body"})
		return
	}
	raw, _ := strings.CutPrefix(strings.TrimSpace(c.GetHeader("Authorization")), "Bearer ")
	raw = strings.TrimSpace(raw)
	userID, presentedTokenID, ok := service.DesktopWorkbenchTokenOwner(raw)
	if !ok {
		_, user, err := service.AuthenticateDesktopAccessToken(raw)
		if err != nil {
			middleware.WriteDesktopError(c, err)
			return
		}
		userID = user.Id
	}
	if err := service.RevokeDesktopWorkbenchKey(userID, body.KeyID, presentedTokenID); err != nil {
		middleware.WriteDesktopError(c, err)
		return
	}
	common.ApiSuccess(c, gin.H{"revoked": true})
}

type desktopPageData struct {
	Nonce      string
	Error      string
	SystemName string
	Request    *service.DesktopAuthorizeRequest
}

func renderDesktopPage(c *gin.Context, data desktopPageData) {
	c.Header("Content-Type", "text/html; charset=utf-8")
	if err := desktopAuthorizeTemplate.Execute(c.Writer, data); err != nil {
		common.SysError(common.LogText("desktop authorize page render failed: %v", err))
	}
}

var desktopAuthorizeTemplate = template.Must(template.New("desktop-authorize").Parse(`<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>授权 Fluxgate Agent</title>
<style nonce="{{.Nonce}}">
body{margin:0;font-family:system-ui,-apple-system,"Segoe UI",sans-serif;background:#f7f5f2;color:#1f1d1a}
main{max-width:380px;margin:48px auto;padding:28px;background:#fff;border-radius:14px;box-shadow:0 2px 14px rgba(0,0,0,.08)}
h1{font-size:20px;margin:0 0 12px}
p{line-height:1.6;color:#4a4540;font-size:14px}
dl{font-size:13px;color:#4a4540;margin:16px 0;display:grid;grid-template-columns:auto 1fr;gap:4px 12px}
dt{color:#8a837b}
.actions{display:flex;gap:12px;margin-top:20px}
button{flex:1;padding:10px 0;border-radius:8px;border:1px solid #d6d0c8;background:#fff;font-size:15px;cursor:pointer}
button.primary{background:#c2410c;border-color:#c2410c;color:#fff}
button:disabled{opacity:.5;cursor:default}
.error{color:#b91c1c}
[hidden]{display:none}
</style>
</head>
<body>
<main>
{{if .Error}}
<h1>无法授权</h1>
<p class="error">{{.Error}}</p>
<p>请回到 Fluxgate Agent 重新发起登录。</p>
{{else}}
<h1>授权 Fluxgate Agent 登录</h1>
<p id="loading">正在确认登录状态…</p>
<section id="consent" hidden>
<p><strong id="account"></strong>，Fluxgate Agent 桌面客户端请求访问你的 {{.SystemName}} 账户：读取账户信息，并为本设备创建专用 API 令牌。</p>
<dl>
<dt>设备</dt><dd>{{.Request.DeviceName}}</dd>
<dt>系统</dt><dd>{{.Request.OS}}</dd>
<dt>版本</dt><dd>{{.Request.AppVersion}}</dd>
</dl>
<p>仅在你本人刚刚从 Fluxgate Agent 发起登录时才点击「允许」。</p>
<div class="actions">
<button type="button" id="deny">拒绝</button>
<button type="button" id="approve" class="primary">允许</button>
</div>
</section>
<p id="failure" class="error" hidden></p>
<script nonce="{{.Nonce}}">
(function () {
  var req = {{.Request}};
  var token = null;
  function el(id) { return document.getElementById(id); }
  function fail(message) {
    el("loading").hidden = true;
    el("failure").textContent = message || "授权失败，请回到 Fluxgate Agent 重试。";
    el("failure").hidden = false;
    el("approve").disabled = false;
    el("deny").disabled = false;
  }
  function decide(decision) {
    el("approve").disabled = true;
    el("deny").disabled = true;
    var body = Object.assign({}, req, { decision: decision });
    fetch("/api/v1/desktop/authorize", {
      method: "POST",
      credentials: "same-origin",
      headers: { "Content-Type": "application/json", "Authorization": "Bearer " + token },
      body: JSON.stringify(body)
    }).then(function (r) {
      return r.json().catch(function () { return null; }).then(function (b) {
        if (r.ok && b && b.data && b.data.redirect_url) { window.location.replace(b.data.redirect_url); return; }
        fail(b && b.message);
      });
    }).catch(function () { fail(); });
  }
  fetch("/api/user/auth/refresh", { method: "POST", credentials: "same-origin", headers: { "Accept": "application/json" } })
    .then(function (r) { return r.ok ? r.json() : null; })
    .catch(function () { return null; })
    .then(function (b) {
      var data = b && b.data;
      if (!data || !data.access_token) {
        window.location.replace("/login?redirect=" + encodeURIComponent(window.location.pathname + window.location.search));
        return;
      }
      token = data.access_token;
      var user = data.user || {};
      el("account").textContent = user.display_name || user.username || "";
      el("loading").hidden = true;
      el("consent").hidden = false;
      el("approve").addEventListener("click", function () { decide("approve"); });
      el("deny").addEventListener("click", function () { decide("deny"); });
    });
})();
</script>
{{end}}
</main>
</body>
</html>
`))
