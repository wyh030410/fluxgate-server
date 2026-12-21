package service

import (
	"sync"
	"testing"

	"github.com/QuantumNous/new-api/model"
	relaycommon "github.com/QuantumNous/new-api/relay/common"
	"github.com/QuantumNous/new-api/relaykit/dto"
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

func TestBillingSessionUnderchargeNeverSettlesSubscription(t *testing.T) {
	funding := &recordingFunding{source: BillingSourceSubscription}
	session := &BillingSession{
		relayInfo:        &relaycommon.RelayInfo{UserSetting: dto.UserSetting{}},
		funding:          funding,
		preConsumedQuota: 100,
	}
	require.NoError(t, session.Settle(150))
	assert.Empty(t, funding.settles)
	charged, difference, source, absorbed := session.settlementRecord(150)
	assert.Equal(t, 100, charged)
	assert.Equal(t, 50, difference)
	assert.Equal(t, BillingSourceSubscription, source)
	assert.True(t, absorbed)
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
