package operation_setting

import (
	"strconv"
	"strings"

	"github.com/QuantumNous/new-api/common"
	"github.com/QuantumNous/new-api/setting/config"
)

// PublicCacheTokenStatsSetting controls when the anonymous pricing endpoint
// may publish an aggregate cache-read rate. Both limits are deliberately
// conservative: they prevent a small number of accounts from being exposed
// through a site-wide aggregate.
type PublicCacheTokenStatsSetting struct {
	MinAccounts                   int `json:"min_accounts"`
	MaxAccountContributionPercent int `json:"max_account_contribution_percent"`
}

var publicCacheTokenStatsSetting = PublicCacheTokenStatsSetting{
	MinAccounts:                   10,
	MaxAccountContributionPercent: 25,
}

func init() {
	config.GlobalConfig.Register("public_cache_token_stats_setting", &publicCacheTokenStatsSetting)
}

func GetPublicCacheTokenStatsSetting() *PublicCacheTokenStatsSetting {
	return &publicCacheTokenStatsSetting
}

func ValidatePublicCacheTokenStatsOption(key, value string) error {
	name, ok := strings.CutPrefix(key, "public_cache_token_stats_setting.")
	if !ok {
		return nil
	}
	n, err := strconv.Atoi(value)
	if err != nil || n < 1 {
		return common.NewMessage("Invalid public cache token stats setting")
	}
	switch name {
	case "min_accounts":
		if n > 1000000 {
			return common.NewMessage("Invalid public cache token stats setting")
		}
	case "max_account_contribution_percent":
		if n > 100 {
			return common.NewMessage("Invalid public cache token stats setting")
		}
	default:
		return common.NewMessage("Invalid public cache token stats setting")
	}
	return nil
}
