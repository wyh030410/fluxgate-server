package middleware

import (
	"errors"
	"net/http"
	"strconv"

	"github.com/QuantumNous/new-api/common"
	"github.com/QuantumNous/new-api/logger"
	"github.com/QuantumNous/new-api/model"
	"github.com/QuantumNous/new-api/service"
	"github.com/gin-gonic/gin"
)

const (
	DesktopSessionContextKey = "desktop_session"
	DesktopUserContextKey    = "desktop_user"
)

// WriteDesktopError answers a desktop API failure as
// {"success":false,"reason":...,"error":...,"message":...}; the desktop
// client reads "reason" (and "error" on the token endpoint).
func WriteDesktopError(c *gin.Context, err error) {
	var desktopErr *service.DesktopError
	if !errors.As(err, &desktopErr) {
		logger.LogError(c.Request.Context(), common.LogText("desktop api internal error (%s %s): %v", c.Request.Method, c.Request.URL.Path, err))
		desktopErr = &service.DesktopError{Status: http.StatusInternalServerError, Reason: "DESKTOP_INTERNAL_ERROR", OAuthError: "server_error", Message: "internal error"}
	}
	if desktopErr.RetryAfter > 0 {
		c.Header("Retry-After", strconv.FormatInt(desktopErr.RetryAfter, 10))
	}
	body := gin.H{"success": false, "reason": desktopErr.Reason, "message": desktopErr.Message}
	if desktopErr.OAuthError != "" {
		body["error"] = desktopErr.OAuthError
	}
	c.Header("Cache-Control", "no-store")
	c.AbortWithStatusJSON(desktopErr.Status, body)
}

// DesktopSessionAuth authenticates "Authorization: Bearer <desktop access
// token>" issued by POST /api/v1/desktop/token.
func DesktopSessionAuth() gin.HandlerFunc {
	return func(c *gin.Context) {
		raw, ok := authorizationToken(c.GetHeader("Authorization"))
		if !ok {
			WriteDesktopError(c, &service.DesktopError{Status: http.StatusUnauthorized, Reason: "DESKTOP_TOKEN_MISSING", OAuthError: "invalid_token", Message: "a desktop access token is required"})
			return
		}
		session, user, err := service.AuthenticateDesktopAccessToken(raw)
		if err != nil {
			WriteDesktopError(c, err)
			return
		}
		c.Set("id", user.Id)
		c.Set(DesktopSessionContextKey, session)
		c.Set(DesktopUserContextKey, user)
		c.Header("Cache-Control", "no-store")
		c.Next()
	}
}

// DesktopKeyRateLimit limits key issuance per user and answers 429 with
// Retry-After (DESKTOP_KEY_RATE_LIMIT per DESKTOP_KEY_RATE_LIMIT_DURATION
// seconds). Must run after DesktopSessionAuth.
func DesktopKeyRateLimit() gin.HandlerFunc {
	return userRateLimitFactory(service.DesktopKeyEnsureLimit(), service.DesktopKeyEnsureWindow(), "DK")
}

// DesktopTokenRateLimit limits the anonymous desktop token and workbench
// revoke endpoints per client IP with the critical limits
// (CRITICAL_RATE_LIMIT_ENABLE), in a bucket of their own: hourly desktop token
// refreshes must not be starved by web console logins and refreshes from the
// same address, and the reverse.
func DesktopTokenRateLimit() gin.HandlerFunc {
	if !common.CriticalRateLimitEnable {
		return defNext
	}
	return rateLimitFactory(common.CriticalRateLimitNum, common.CriticalRateLimitDuration, "DT")
}

func DesktopSessionFromContext(c *gin.Context) (*model.DesktopSession, *model.UserBase) {
	session, _ := c.Get(DesktopSessionContextKey)
	user, _ := c.Get(DesktopUserContextKey)
	s, _ := session.(*model.DesktopSession)
	u, _ := user.(*model.UserBase)
	return s, u
}
