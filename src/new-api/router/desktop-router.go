package router

import (
	"github.com/QuantumNous/new-api/controller"
	"github.com/QuantumNous/new-api/middleware"

	"github.com/gin-gonic/gin"
)

// SetDesktopPageRouter registers the server-rendered consent page the
// Fluxgate Agent desktop app opens in its sign-in window.
func SetDesktopPageRouter(router *gin.Engine) {
	router.GET("/oauth/desktop/authorize",
		middleware.RouteTag("web"),
		middleware.GlobalAPIRateLimit(),
		controller.DesktopAuthorizePage,
	)
}

// setDesktopApiRoutes registers /api/v1/desktop/* and /api/v1/settings/public
// on the /api group. Except for the consent decision (browser session), they
// authenticate with desktop access tokens, not dashboard credentials.
func setDesktopApiRoutes(apiRouter *gin.RouterGroup) {
	apiRouter.GET("/v1/settings/public", middleware.DisableCache(), controller.DesktopPublicSettings)

	// The token and workbench revoke routes take requests before any
	// authentication, so their bodies are capped like other anonymous routes.
	anonymousBodyLimit := middleware.AnonymousRequestBodyLimit()
	desktop := apiRouter.Group("/v1/desktop")
	desktop.Use(middleware.DisableCache())
	{
		desktop.POST("/authorize", middleware.UserAuth(), middleware.CriticalRateLimit(), controller.DesktopAuthorizeDecide)
		desktop.POST("/token", middleware.DesktopTokenRateLimit(), anonymousBodyLimit, controller.DesktopToken)
		desktop.POST("/workbench/keys/revoke", middleware.DesktopTokenRateLimit(), anonymousBodyLimit, controller.DesktopWorkbenchRevoke)

		session := desktop.Group("")
		session.Use(middleware.DesktopSessionAuth())
		{
			session.GET("/me", controller.DesktopMe)
			session.POST("/revoke", controller.DesktopRevoke)
			session.GET("/studio/catalog", controller.DesktopStudioCatalog)
			session.GET("/studio/overview", controller.DesktopStudioOverview)
			session.GET("/usage/summary", controller.DesktopUsageSummary)
			session.GET("/usage/trend", controller.DesktopUsageTrend)
			session.GET("/usage/models", controller.DesktopUsageModels)
			session.GET("/usage/logs", controller.DesktopUsageLogs)
			session.POST("/keys/ensure", middleware.DesktopKeyRateLimit(), controller.DesktopEnsureKey)
			session.POST("/workbench/keys", middleware.DesktopKeyRateLimit(), controller.DesktopWorkbenchIssue)
			session.POST("/workbench/keys/renew", middleware.DesktopKeyRateLimit(), controller.DesktopWorkbenchRenew)
		}
	}
}
