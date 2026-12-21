package router

import (
	"net/http"
	"testing"
	"time"

	"github.com/QuantumNous/new-api/constant"
	"github.com/QuantumNous/new-api/model"
	"github.com/QuantumNous/new-api/relaykit/dto"
	"github.com/QuantumNous/new-api/setting/ratio_setting"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

const a1SwitchOffModel = "claude-sonnet-5-5"

// a1SwitchOffBody deliberately omits max_tokens.  The production estimator is
// therefore responsible for the reservation; no test-only BillingSession is
// injected into this HTTP path.
const a1SwitchOffBody = `{"model":"` + a1SwitchOffModel + `","messages":[{"role":"user","content":"hi TAG:a1-off"}]}`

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

func TestSubscriptionRelayHTTPSettlementDifferences(t *testing.T) {
	previousModel := ratio_setting.ModelRatio2JSONString()
	previousCompletion := ratio_setting.CompletionRatio2JSONString()
	previousCache := ratio_setting.CacheRatio2JSONString()
	t.Cleanup(func() {
		require.NoError(t, ratio_setting.UpdateModelRatioByJSONString(previousModel))
		require.NoError(t, ratio_setting.UpdateCompletionRatioByJSONString(previousCompletion))
		require.NoError(t, ratio_setting.UpdateCacheRatioByJSONString(previousCache))
	})

	for _, tc := range []struct {
		name       string
		usage      string
		wantDue    int
		wantPrepay int64
		wantPrompt int
		wantOutput int
	}{
		{
			name:       "positive_difference_charges_after_normal_reservation",
			usage:      `"usage":{"prompt_tokens":5,"completion_tokens":0,"total_tokens":5}`,
			wantDue:    5,
			wantPrepay: 1,
			wantPrompt: 5,
			wantOutput: 0,
		},
		{
			name:       "negative_difference_refunds_normal_reservation",
			usage:      `"usage":{"prompt_tokens":0,"completion_tokens":0,"total_tokens":0}`,
			wantDue:    0,
			wantPrepay: 1,
			wantPrompt: 0,
			wantOutput: 0,
		},
		{
			name:       "zero_difference_keeps_normal_reservation",
			usage:      `"usage":{"prompt_tokens":1,"completion_tokens":0,"total_tokens":1}`,
			wantDue:    1,
			wantPrepay: 1,
			wantPrompt: 1,
			wantOutput: 0,
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			harness := newRelayHarness(t)
			require.NoError(t, ratio_setting.UpdateModelRatioByJSONString(`{"`+a1SwitchOffModel+`":1}`))
			require.NoError(t, ratio_setting.UpdateCompletionRatioByJSONString(`{"`+a1SwitchOffModel+`":5}`))
			require.NoError(t, ratio_setting.UpdateCacheRatioByJSONString(`{"`+a1SwitchOffModel+`":0}`))
			require.NoError(t, model.DB.AutoMigrate(&model.SubscriptionPlan{}))

			var user model.User
			require.NoError(t, model.DB.First(&user, harness.userID).Error)
			user.SetSetting(dto.UserSetting{BillingPreference: "subscription_only", ChargeUnderestimatedUsage: false})
			require.NoError(t, model.DB.Model(&model.User{}).Where("id = ?", user.Id).Update("setting", user.Setting).Error)
			require.NoError(t, model.DB.Create(&model.SubscriptionPlan{Id: 1, Title: "a1-switch-off", TotalAmount: 100000}).Error)
			require.NoError(t, model.DB.Create(&model.UserSubscription{UserId: user.Id, PlanId: 1, AmountTotal: 100000, Status: "active", StartTime: time.Now().Add(-time.Minute).Unix(), EndTime: time.Now().Add(time.Hour).Unix()}).Error)
			harness.upstream.respond = respondWith(http.StatusOK, "application/json", `{"id":"chatcmpl-a1","object":"chat.completion","created":1730000000,"model":"`+a1SwitchOffModel+`","choices":[{"index":0,"message":{"role":"assistant","content":""},"finish_reason":"stop"}],`+tc.usage+`}`)
			channel := harness.newChannel(constant.ChannelTypeOpenAI, "sk-static")
			channel.Models = a1SwitchOffModel
			channel = harness.install(t, channel)

			var beforeUser model.User
			var beforeChannel model.Channel
			require.NoError(t, model.DB.First(&beforeUser, user.Id).Error)
			require.NoError(t, model.DB.First(&beforeChannel, channel.Id).Error)
			outcome := harness.post(t, "/v1/chat/completions", a1SwitchOffBody)
			require.Equal(t, http.StatusOK, outcome.status, outcome.body)
			require.Len(t, harness.upstream.captured(), 1)

			var pre model.SubscriptionPreConsumeRecord
			require.NoError(t, model.DB.Where("user_id = ?", user.Id).Order("id DESC").First(&pre).Error)
			assert.Equal(t, tc.wantPrepay, pre.PreConsumed, "normal estimator reservation")
			var receipt model.WalletSettlementReceipt
			require.NoError(t, model.DB.Where("user_id = ?", user.Id).Order("id DESC").First(&receipt).Error)
			assert.Equal(t, tc.wantDue, receipt.Due)
			assert.Equal(t, tc.wantDue, receipt.Charged)
			assert.EqualValues(t, tc.wantDue, receipt.SubscriptionCharged)
			assert.EqualValues(t, tc.wantPrepay, receipt.SubscriptionPrepaid)
			assert.Zero(t, receipt.WalletCharged)
			assert.Zero(t, receipt.Outstanding)
			assert.False(t, receipt.WalletAuthorized)
			assert.Equal(t, tc.wantDue, outcome.quota, "token quota follows final customer charge")
			assert.Equal(t, tc.wantDue, outcome.log.Quota, "consume log follows final customer charge")
			var afterUser model.User
			var afterChannel model.Channel
			require.NoError(t, model.DB.First(&afterUser, user.Id).Error)
			require.NoError(t, model.DB.First(&afterChannel, channel.Id).Error)
			assert.Equal(t, tc.wantDue, afterUser.UsedQuota-beforeUser.UsedQuota)
			assert.EqualValues(t, tc.wantDue, afterChannel.UsedQuota-beforeChannel.UsedQuota)
			assert.Equal(t, tc.wantPrompt, outcome.log.PromptTokens)
			assert.Equal(t, tc.wantOutput, outcome.log.CompletionTokens)
		})
	}
}
