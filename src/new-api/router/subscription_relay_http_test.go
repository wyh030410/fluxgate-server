package router

import (
	"net/http"
	"testing"
	"time"

	"github.com/QuantumNous/new-api/constant"
	"github.com/QuantumNous/new-api/model"
	"github.com/QuantumNous/new-api/relaykit/dto"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestSubscriptionRelayHTTPProjectsPartialSettlement(t *testing.T) {
	harness := newRelayHarness(t)
	require.NoError(t, model.DB.AutoMigrate(&model.SubscriptionPlan{}))
	var user model.User
	require.NoError(t, model.DB.First(&user, harness.userID).Error)
	user.SetSetting(dto.UserSetting{BillingPreference: "subscription_only", ChargeUnderestimatedUsage: false})
	require.NoError(t, model.DB.Model(&model.User{}).Where("id = ?", user.Id).Update("setting", user.Setting).Error)
	require.NoError(t, model.DB.Create(&model.SubscriptionPlan{Id: 1, Title: "relay-subscription", TotalAmount: 40}).Error)
	require.NoError(t, model.DB.Create(&model.UserSubscription{UserId: user.Id, PlanId: 1, AmountTotal: 40, AmountUsed: 0, Status: "active", StartTime: time.Now().Add(-time.Minute).Unix(), EndTime: time.Now().Add(time.Hour).Unix()}).Error)
	harness.upstream.respond = respondWith(http.StatusOK, "application/json", `{"id":"chatcmpl-sub","object":"chat.completion","created":1730000000,"model":"gpt-4o-mini","choices":[{"index":0,"message":{"role":"assistant","content":"hi"},"finish_reason":"stop"}],"usage":{"prompt_tokens":8000,"completion_tokens":9067,"total_tokens":17067}}`)
	channel := harness.install(t, harness.newChannel(constant.ChannelTypeOpenAI, "sk-static"))
	var beforeUser model.User
	require.NoError(t, model.DB.First(&beforeUser, user.Id).Error)
	var beforeChannel model.Channel
	require.NoError(t, model.DB.First(&beforeChannel, channel.Id).Error)

	outcome := harness.post(t, "/v1/chat/completions", relayTestBody)
	require.Equal(t, http.StatusOK, outcome.status, outcome.body)
	assert.Len(t, harness.upstream.captured(), 1)
	var receipt model.WalletSettlementReceipt
	require.NoError(t, model.DB.Where("user_id = ?", user.Id).Order("id DESC").First(&receipt).Error)
	assert.Equal(t, 3320, receipt.Due)
	assert.Equal(t, 40, receipt.Charged)
	assert.Equal(t, int64(40), receipt.SubscriptionCharged)
	assert.Zero(t, receipt.WalletCharged)
	assert.Equal(t, 3280, receipt.Outstanding)
	assert.False(t, receipt.WalletAuthorized)
	var subscription model.UserSubscription
	require.NoError(t, model.DB.First(&subscription).Error)
	assert.Equal(t, int64(40), subscription.AmountUsed)
	assert.Equal(t, 40, outcome.quota, "token allowance reflects the durable customer charge")
	assert.Equal(t, 40, outcome.log.Quota, "consume log projects the durable customer charge")
	var afterUser model.User
	require.NoError(t, model.DB.First(&afterUser, user.Id).Error)
	var afterChannel model.Channel
	require.NoError(t, model.DB.First(&afterChannel, channel.Id).Error)
	assert.Equal(t, 40, afterUser.UsedQuota-beforeUser.UsedQuota, "user usage projects the durable customer charge")
	assert.EqualValues(t, 40, afterChannel.UsedQuota-beforeChannel.UsedQuota, "channel usage projects the durable customer charge")
	assert.Equal(t, 8000, outcome.log.PromptTokens)
	assert.Equal(t, 9067, outcome.log.CompletionTokens)
}
