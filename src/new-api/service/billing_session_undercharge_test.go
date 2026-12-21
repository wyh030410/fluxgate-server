package service

import (
	"errors"
	"net/http/httptest"
	"sync"
	"testing"

	"github.com/QuantumNous/new-api/model"
	relaycommon "github.com/QuantumNous/new-api/relay/common"
	"github.com/QuantumNous/new-api/relaykit/dto"
	"github.com/gin-gonic/gin"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

type recordingFunding struct {
	source  string
	settles []int
}

func (f *recordingFunding) Source() string         { return f.source }
func (*recordingFunding) PreConsume(int) error     { return nil }
func (f *recordingFunding) Settle(delta int) error { f.settles = append(f.settles, delta); return nil }
func (*recordingFunding) Refund() error            { return nil }

func TestBillingSessionUnderchargeSettlementRequiresExplicitWalletConsent(t *testing.T) {
	tests := []struct {
		name       string
		enabled    bool
		wantQuota  int
		wantAbsorb bool
	}{
		{name: "wallet normal settlement charges difference", wantQuota: 850},
		{name: "wallet consent does not change normal settlement", enabled: true, wantQuota: 850},
	}

	for index, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			truncate(t)
			userID := 8_100 + index
			// The seed is the post-reservation wallet balance: settlement may only
			// change the 50 quota undercharge, not charge the request twice.
			seedUser(t, userID, 900)
			info := &relaycommon.RelayInfo{UserId: userID, RequestId: "wallet-undercharge-" + tc.name, IsPlayground: true, UserSetting: dto.UserSetting{ChargeUnderestimatedUsage: tc.enabled}}
			session := &BillingSession{
				relayInfo:        info,
				funding:          &WalletFunding{userId: userID, consumed: 100},
				preConsumedQuota: 100,
			}

			require.NoError(t, session.Settle(150))
			require.NoError(t, session.Settle(150), "retry must be idempotent")

			quota, err := model.GetUserQuota(userID, false)
			require.NoError(t, err)
			assert.Equal(t, tc.wantQuota, quota)
			charged, difference, source, absorbed := session.settlementRecord(150)
			assert.Equal(t, 50, difference)
			assert.Equal(t, BillingSourceWallet, source)
			assert.Equal(t, tc.wantAbsorb, absorbed)
			if tc.wantAbsorb {
				assert.Equal(t, 100, charged)
			} else {
				assert.Equal(t, 150, charged)
			}
		})
	}
}

func TestBillingSessionSubscriptionSettlementRequiresPersistentIdentity(t *testing.T) {
	funding := &recordingFunding{source: BillingSourceSubscription}
	session := &BillingSession{
		relayInfo:        &relaycommon.RelayInfo{UserSetting: dto.UserSetting{}},
		funding:          funding,
		preConsumedQuota: 100,
	}
	require.Error(t, session.Settle(150))
	assert.Empty(t, funding.settles)
	charged, difference, source, absorbed := session.settlementRecord(150)
	assert.Equal(t, 150, charged)
	assert.Equal(t, 50, difference)
	assert.Equal(t, BillingSourceSubscription, source)
	assert.False(t, absorbed)
}

func TestBillingSessionSubscriptionUnderchargePersistsCommittedReceipt(t *testing.T) {
	truncate(t)
	const userID = 8_230
	const subscriptionID = 8_230
	seedUser(t, userID, 500)
	seedSubscription(t, subscriptionID, userID, 11, 11)
	info := &relaycommon.RelayInfo{
		UserId:       userID,
		RequestId:    "subscription-due-3320",
		IsPlayground: true,
		UserSetting:  dto.UserSetting{},
	}
	session := &BillingSession{
		relayInfo:        info,
		funding:          &SubscriptionFunding{userId: userID, subscriptionId: subscriptionID, preConsumed: 11},
		preConsumedQuota: 11,
	}
	require.NoError(t, session.Settle(3320))
	require.NotNil(t, session.settlementReceipt)
	require.Equal(t, int64(11), session.settlementReceipt.SubscriptionCharged)
	require.Zero(t, session.settlementReceipt.WalletCharged)
	require.Equal(t, 3309, session.settlementReceipt.Outstanding)
	require.True(t, session.underchargeAbsorbed)
	require.NoError(t, session.Settle(3320), "same process retry must reuse receipt")
	var receipt model.WalletSettlementReceipt
	require.NoError(t, model.DB.Where("user_id = ? AND request_id = ?", userID, info.RequestId).First(&receipt).Error)
	require.Equal(t, 3320, receipt.Due)
	require.Equal(t, 11, receipt.Charged)
}

func TestSettleBillingProjectsCommittedSubscriptionReceipt(t *testing.T) {
	truncate(t)
	const userID = 8_231
	const subscriptionID = 8_231
	seedUser(t, userID, 500)
	seedSubscription(t, subscriptionID, userID, 11, 11)
	ctx, _ := gin.CreateTestContext(httptest.NewRecorder())
	info := &relaycommon.RelayInfo{UserId: userID, RequestId: "subscription-log-3320", IsPlayground: true, BillingSource: BillingSourceSubscription, FinalPreConsumedQuota: 11}
	session := &BillingSession{
		relayInfo:        info,
		funding:          &SubscriptionFunding{userId: userID, subscriptionId: subscriptionID, preConsumed: 11},
		preConsumedQuota: 11,
	}
	info.Billing = session
	require.NoError(t, SettleBilling(ctx, info, 3320))
	raw, ok := ctx.Get(model.WalletSettlementKey)
	require.True(t, ok)
	settlement, ok := raw.(model.WalletSettlement)
	require.True(t, ok)
	require.Equal(t, 11, settlement.Charged)
	require.Equal(t, int64(11), settlement.SubscriptionCharged)
	require.Zero(t, settlement.WalletCharged)
	require.Equal(t, 3309, settlement.Outstanding)
	require.Equal(t, 3309, settlement.PlatformAbsorbed)
	assert.True(t, settlement.UnderchargeAbsorbed)
}

func TestBillingSessionUnderchargeConcurrentSettlementChargesOnce(t *testing.T) {
	truncate(t)
	const userID = 8_200
	seedUser(t, userID, 900)
	session := &BillingSession{
		relayInfo:        &relaycommon.RelayInfo{UserId: userID, IsPlayground: true, UserSetting: dto.UserSetting{ChargeUnderestimatedUsage: true}},
		funding:          &WalletFunding{userId: userID, consumed: 100},
		preConsumedQuota: 100,
	}
	var wait sync.WaitGroup
	errs := make(chan error, 8)
	for range 8 {
		wait.Add(1)
		go func() {
			defer wait.Done()
			errs <- session.Settle(150)
		}()
	}
	wait.Wait()
	close(errs)
	for err := range errs {
		require.NoError(t, err)
	}
	quota, err := model.GetUserQuota(userID, false)
	require.NoError(t, err)
	assert.Equal(t, 850, quota)
}

func TestBillingSessionWalletUnderchargePersistsPartialPayment(t *testing.T) {
	truncate(t)
	const userID = 8_240
	// The first 100 were pre-consumed before this test's settlement.  Only 20
	// remain for the 50-quota undercharge, so 30 must remain durably pending.
	seedUser(t, userID, 20)
	ctx, _ := gin.CreateTestContext(httptest.NewRecorder())
	info := &relaycommon.RelayInfo{UserId: userID, RequestId: "wallet-partial-due", IsPlayground: true, BillingSource: BillingSourceWallet, FinalPreConsumedQuota: 100}
	session := &BillingSession{relayInfo: info, funding: &WalletFunding{userId: userID, consumed: 100}, preConsumedQuota: 100}
	info.Billing = session

	require.NoError(t, SettleBilling(ctx, info, 150))
	var receipt model.WalletSettlementReceipt
	require.NoError(t, model.DB.Where("user_id = ? AND request_id = ?", userID, info.RequestId).First(&receipt).Error)
	require.Equal(t, 50, receipt.Due)
	require.Equal(t, 20, receipt.Charged)
	require.Equal(t, 30, receipt.Outstanding)
	quota, err := model.GetUserQuota(userID, false)
	require.NoError(t, err)
	require.Zero(t, quota)

	raw, ok := ctx.Get(model.WalletSettlementKey)
	require.True(t, ok)
	settlement, ok := raw.(model.WalletSettlement)
	require.True(t, ok)
	require.Equal(t, 150, settlement.Due)
	require.Equal(t, 120, settlement.Charged)
	require.Equal(t, 120, settlement.WalletCharged)
	require.Equal(t, 30, settlement.Outstanding)
	assert.True(t, settlement.UnderchargeAbsorbed)

	// A replay observes the committed receipt and neither debits nor creates a
	// second pending amount.
	retry := &BillingSession{relayInfo: info, funding: &WalletFunding{userId: userID, consumed: 100}, preConsumedQuota: 100}
	require.NoError(t, retry.Settle(150))
	var count int64
	require.NoError(t, model.DB.Model(&model.WalletSettlementReceipt{}).Where("user_id = ? AND request_id = ?", userID, info.RequestId).Count(&count).Error)
	require.Equal(t, int64(1), count)
}

// A trusted wallet can reach settlement with no reservation at all.  It still
// uses the same durable request identity: only the actually available balance
// is paid and the remainder is explicitly pending, rather than being silently
// treated as a successful full debit.
func TestBillingSessionTrustedWalletUnderchargePersistsPartialPayment(t *testing.T) {
	truncate(t)
	const userID = 8_241
	seedUser(t, userID, 20)
	ctx, _ := gin.CreateTestContext(httptest.NewRecorder())
	info := &relaycommon.RelayInfo{UserId: userID, RequestId: "trusted-wallet-partial-due", IsPlayground: true, BillingSource: BillingSourceWallet}
	session := &BillingSession{relayInfo: info, funding: &WalletFunding{userId: userID}, trusted: true}
	info.Billing = session

	require.NoError(t, SettleBilling(ctx, info, 50))
	var receipt model.WalletSettlementReceipt
	require.NoError(t, model.DB.Where("user_id = ? AND request_id = ?", userID, info.RequestId).First(&receipt).Error)
	require.Equal(t, 50, receipt.Due)
	require.Equal(t, 20, receipt.Charged)
	require.Equal(t, 30, receipt.Outstanding)
	quota, err := model.GetUserQuota(userID, false)
	require.NoError(t, err)
	require.Zero(t, quota)

	raw, ok := ctx.Get(model.WalletSettlementKey)
	require.True(t, ok)
	settlement, ok := raw.(model.WalletSettlement)
	require.True(t, ok)
	require.Equal(t, 50, settlement.Due)
	require.Equal(t, 20, settlement.Charged)
	require.Equal(t, 30, settlement.Outstanding)
}

func TestBillingSessionWalletUnderchargeRollsBackAndRetries(t *testing.T) {
	truncate(t)
	const userID = 8_242
	seedUser(t, userID, 20)
	ctx, _ := gin.CreateTestContext(httptest.NewRecorder())
	info := &relaycommon.RelayInfo{UserId: userID, RequestId: "wallet-partial-retry", IsPlayground: true, BillingSource: BillingSourceWallet, FinalPreConsumedQuota: 100}
	session := &BillingSession{relayInfo: info, funding: &WalletFunding{userId: userID, consumed: 100}, preConsumedQuota: 100}
	info.Billing = session

	model.SetWalletSettlementBeforeCommitForTest(func() error { return errors.New("temporary settlement database failure") })
	t.Cleanup(func() { model.SetWalletSettlementBeforeCommitForTest(nil) })
	require.Error(t, SettleBilling(ctx, info, 150))
	var count int64
	require.NoError(t, model.DB.Model(&model.WalletSettlementReceipt{}).Where("user_id = ? AND request_id = ?", userID, info.RequestId).Count(&count).Error)
	require.Zero(t, count, "failed settlement must not leave a success receipt")
	quota, err := model.GetUserQuota(userID, false)
	require.NoError(t, err)
	require.Equal(t, 20, quota, "failed settlement must roll back the available balance")
	_, ok := ctx.Get(model.WalletSettlementKey)
	require.False(t, ok, "failed settlement must not publish a success log projection")

	model.SetWalletSettlementBeforeCommitForTest(nil)
	require.NoError(t, SettleBilling(ctx, info, 150))
	require.NoError(t, model.DB.Model(&model.WalletSettlementReceipt{}).Where("user_id = ? AND request_id = ?", userID, info.RequestId).Count(&count).Error)
	require.Equal(t, int64(1), count)
	quota, err = model.GetUserQuota(userID, false)
	require.NoError(t, err)
	require.Zero(t, quota)
}
