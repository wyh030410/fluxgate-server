package model

import (
	"testing"

	"github.com/QuantumNous/new-api/common"
	"github.com/QuantumNous/new-api/setting/config"
	"github.com/QuantumNous/new-api/setting/ratio_setting"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func withPricingStatusConfig(t *testing.T, modes, expressions map[string]string) {
	t.Helper()
	saved := make(map[string]string)
	require.NoError(t, config.GlobalConfig.SaveToDB(func(key, value string) error {
		if key == "billing_setting.billing_mode" || key == "billing_setting.billing_expr" {
			saved[key] = value
		}
		return nil
	}))
	t.Cleanup(func() { require.NoError(t, config.GlobalConfig.LoadFromDB(saved)) })

	modeBytes, err := common.Marshal(modes)
	require.NoError(t, err)
	expressionBytes, err := common.Marshal(expressions)
	require.NoError(t, err)
	require.NoError(t, config.GlobalConfig.LoadFromDB(map[string]string{
		"billing_setting.billing_mode": string(modeBytes),
		"billing_setting.billing_expr": string(expressionBytes),
	}))
}

func withPricingStatusRatios(t *testing.T, ratios, prices map[string]float64) {
	t.Helper()
	savedRatios := ratio_setting.GetModelRatioCopy()
	savedPrices := ratio_setting.GetModelPriceCopy()
	t.Cleanup(func() {
		data, err := common.Marshal(savedRatios)
		require.NoError(t, err)
		require.NoError(t, ratio_setting.UpdateModelRatioByJSONString(string(data)))
		data, err = common.Marshal(savedPrices)
		require.NoError(t, err)
		require.NoError(t, ratio_setting.UpdateModelPriceByJSONString(string(data)))
	})

	data, err := common.Marshal(ratios)
	require.NoError(t, err)
	require.NoError(t, ratio_setting.UpdateModelRatioByJSONString(string(data)))
	data, err = common.Marshal(prices)
	require.NoError(t, err)
	require.NoError(t, ratio_setting.UpdateModelPriceByJSONString(string(data)))
}

func TestPricingConfigStatusUsesResolvedConfigurationSource(t *testing.T) {
	// A configured amount deliberately equals the generic fallback. The source,
	// not the displayed number, determines its public status.
	withPricingStatusRatios(t, map[string]float64{
		"pricing-status-ratio": 37.5,
	}, map[string]float64{
		"pricing-status-per-call": 37.5,
	})
	withPricingStatusConfig(t, map[string]string{
		"pricing-status-expression": "tiered_expr",
		"pricing-status-invalid":    "tiered_expr",
	}, map[string]string{
		"pricing-status-expression": `tier("base", p * 2 + c * 8)`,
		"pricing-status-invalid":    "not valid expr(",
	})

	assert.Equal(t, PricingConfigStatusExplicit, pricingConfigStatus("pricing-status-ratio"))
	assert.Equal(t, PricingConfigStatusExplicit, pricingConfigStatus("pricing-status-per-call"))
	assert.Equal(t, PricingConfigStatusExplicit, pricingConfigStatus("pricing-status-expression"))
	assert.Equal(t, PricingConfigStatusExplicit, pricingConfigStatus("gpt-image-2"), "active built-in expression is a real configuration")
	assert.Equal(t, PricingConfigStatusFallback, pricingConfigStatus("pricing-status-no-entry"))
	assert.Equal(t, PricingConfigStatusUnknown, pricingConfigStatus("pricing-status-invalid"))

}
