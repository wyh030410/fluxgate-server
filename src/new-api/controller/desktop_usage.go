package controller

import (
	"cmp"
	"net/http"
	"slices"
	"strconv"
	"time"

	"github.com/QuantumNous/new-api/common"
	"github.com/QuantumNous/new-api/middleware"
	"github.com/QuantumNous/new-api/model"
	"github.com/QuantumNous/new-api/service"
	"github.com/QuantumNous/new-api/setting/operation_setting"
	"github.com/gin-gonic/gin"
)

var desktopUsageZone = time.FixedZone("UTC+8", 8*60*60)

type desktopUsageTotals struct {
	Requests     int     `json:"requests"`
	InputTokens  int64   `json:"input_tokens"`
	OutputTokens int64   `json:"output_tokens"`
	Cost         float64 `json:"cost"`
	BalanceCost  float64 `json:"balance_cost"`
}

type desktopUsagePoint struct {
	Date string `json:"date"`
	desktopUsageTotals
}

type desktopUsageModel struct {
	Model string `json:"model"`
	desktopUsageTotals
}

func desktopUsageCost(log *model.Log) (cost float64, subscription bool) {
	var other struct {
		BillingSource string `json:"billing_source"`
	}
	// Older records omit the billing source. They represent ordinary usage.
	_ = common.UnmarshalJsonStr(log.Other, &other)
	// The shipped desktop labels these values in CNY, independent of the
	// console display currency. Use recorded quota, never current model prices.
	return float64(log.Quota) / common.QuotaPerUnit * operation_setting.USDExchangeRate,
		other.BillingSource == "subscription"
}

func (totals *desktopUsageTotals) add(log *model.Log) {
	cost, subscription := desktopUsageCost(log)
	totals.Requests++
	totals.InputTokens += int64(log.PromptTokens)
	totals.OutputTokens += int64(log.CompletionTokens)
	totals.Cost += cost
	if !subscription {
		totals.BalanceCost += cost
	}
}

func desktopUsageInvalid(c *gin.Context, message string) {
	middleware.WriteDesktopError(c, &service.DesktopError{
		Status: http.StatusBadRequest, Reason: "DESKTOP_REQUEST_INVALID", Message: message,
	})
}

func streamDesktopUsage(c *gin.Context, trend bool, visit func(*model.Log) error) bool {
	now := time.Now().In(desktopUsageZone)
	start := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, desktopUsageZone)
	rangeName := c.DefaultQuery("range", "7d")
	switch {
	case rangeName == "7d":
		start = start.AddDate(0, 0, -6)
	case rangeName == "30d":
		start = start.AddDate(0, 0, -29)
	case rangeName == "today" && !trend:
	case rangeName == "month" && !trend:
		start = time.Date(now.Year(), now.Month(), 1, 0, 0, 0, 0, desktopUsageZone)
	default:
		desktopUsageInvalid(c, "unsupported usage range")
		return false
	}
	_, user := middleware.DesktopSessionFromContext(c)
	err := model.StreamUserLogs(c.Request.Context(), user.Id, model.LogFilter{
		Type: model.LogTypeConsume, StartTimestamp: start.Unix(), EndTimestamp: now.Unix(),
	}, visit)
	if err != nil {
		middleware.WriteDesktopError(c, err)
	}
	return err == nil
}

func DesktopUsageSummary(c *gin.Context) {
	var totals desktopUsageTotals
	if streamDesktopUsage(c, false, func(log *model.Log) error {
		totals.add(log)
		return nil
	}) {
		common.ApiSuccess(c, totals)
	}
}

func DesktopUsageTrend(c *gin.Context) {
	byDay := make(map[string]desktopUsageTotals)
	if !streamDesktopUsage(c, true, func(log *model.Log) error {
		day := time.Unix(log.CreatedAt, 0).In(desktopUsageZone).Format(time.DateOnly)
		totals := byDay[day]
		totals.add(log)
		byDay[day] = totals
		return nil
	}) {
		return
	}
	points := make([]desktopUsagePoint, 0, len(byDay))
	for date, totals := range byDay {
		points = append(points, desktopUsagePoint{Date: date, desktopUsageTotals: totals})
	}
	slices.SortFunc(points, func(a, b desktopUsagePoint) int { return cmp.Compare(a.Date, b.Date) })
	common.ApiSuccess(c, points)
}

func DesktopUsageModels(c *gin.Context) {
	byModel := make(map[string]desktopUsageTotals)
	if !streamDesktopUsage(c, false, func(log *model.Log) error {
		totals := byModel[log.ModelName]
		totals.add(log)
		byModel[log.ModelName] = totals
		return nil
	}) {
		return
	}
	rows := make([]desktopUsageModel, 0, len(byModel))
	for name, totals := range byModel {
		rows = append(rows, desktopUsageModel{Model: name, desktopUsageTotals: totals})
	}
	slices.SortFunc(rows, func(a, b desktopUsageModel) int {
		if cost := cmp.Compare(b.Cost, a.Cost); cost != 0 {
			return cost
		}
		return cmp.Compare(a.Model, b.Model)
	})
	common.ApiSuccess(c, rows)
}

func DesktopUsageLogs(c *gin.Context) {
	page, pageErr := strconv.Atoi(c.DefaultQuery("page", "1"))
	size, sizeErr := strconv.Atoi(c.DefaultQuery("page_size", "50"))
	const maxOffset = 10000
	if pageErr != nil || sizeErr != nil || size < 1 || size > 100 || page < 1 || page-1 > maxOffset/size {
		desktopUsageInvalid(c, "invalid usage pagination")
		return
	}
	// The current Claude-only gateway issues this saved token label. Map it
	// to "studio", the filter and display value understood by shipped clients.
	const studioTokenName = "Fluxgate Agent (" + service.DesktopClientKindStudioClaude + ")"
	filter := model.LogFilter{Type: model.LogTypeConsume}
	switch c.Query("client_kind") {
	case "":
	case "studio", service.DesktopClientKindStudioClaude:
		filter.TokenName = studioTokenName
	default:
		desktopUsageInvalid(c, "unsupported usage client kind")
		return
	}
	_, user := middleware.DesktopSessionFromContext(c)
	logs, total, err := model.GetUserLogs(user.Id, filter, (page-1)*size, size)
	if err != nil {
		middleware.WriteDesktopError(c, err)
		return
	}
	items := make([]gin.H, 0, len(logs))
	for _, log := range logs {
		cost, subscription := desktopUsageCost(log)
		kind, billingType := "other", 0
		if log.TokenName == studioTokenName {
			kind = "studio"
		}
		if subscription {
			billingType = 1
		}
		items = append(items, gin.H{
			"id": log.Id, "created_at": service.DesktopRFC3339(log.CreatedAt), "model": log.ModelName,
			"input_tokens": log.PromptTokens, "output_tokens": log.CompletionTokens,
			"cost": cost, "client_kind": kind, "billing_type": billingType,
		})
	}
	common.ApiSuccess(c, gin.H{"items": items, "total": total})
}
