package controller

import (
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"github.com/QuantumNous/new-api/common"
	"github.com/QuantumNous/new-api/constant"
	"github.com/QuantumNous/new-api/model"
	"github.com/QuantumNous/new-api/service"
	"github.com/glebarez/sqlite"
	"github.com/stretchr/testify/require"
	"gorm.io/gorm"
)

// TestMidjourneyPollingTerminalEvidenceRetriesAtomically exercises the same
// persisted task shape created by /mj/submit/imagine, then drives it through
// the production poll endpoint. A missing evidence table makes the first
// terminal conversion fail; after the schema is available, the same poll is a
// safe retry. This proves the status, receipt, and unknown cache evidence are
// one transaction instead of a terminal update followed by an unrepeatable
// best-effort write.
func TestMidjourneyPollingTerminalEvidenceRetriesAtomically(t *testing.T) {
	service.InitHttpClient()
	previousDB, previousLogDB := model.DB, model.LOG_DB
	previousExport, previousMemory := common.DataExportEnabled, common.MemoryCacheEnabled
	dsn := fmt.Sprintf("file:%s?mode=memory&cache=shared", t.Name())
	db, err := gorm.Open(sqlite.Open(dsn), &gorm.Config{})
	require.NoError(t, err)
	model.DB, model.LOG_DB = db, db
	common.DataExportEnabled, common.MemoryCacheEnabled = true, false
	t.Cleanup(func() {
		model.DB, model.LOG_DB = previousDB, previousLogDB
		common.DataExportEnabled, common.MemoryCacheEnabled = previousExport, previousMemory
	})
	require.NoError(t, db.AutoMigrate(&model.User{}, &model.Channel{}, &model.Midjourney{}, &model.TaskUsageDelivery{}))
	require.NoError(t, db.Create(&model.User{Id: 41, Username: "mj-terminal-evidence", Group: "default", Quota: 9000}).Error)

	var polls atomic.Int32
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		require.Equal(t, http.MethodPost, r.Method)
		require.Equal(t, "/mj/task/list-by-condition", r.URL.Path)
		polls.Add(1)
		_, _ = w.Write([]byte(`[{"id":"upstream-imagine-41","status":"SUCCESS","progress":"100%","finishTime":1730000000000,"imageUrl":"https://example.test/image.png"}]`))
	}))
	t.Cleanup(upstream.Close)
	channel := model.Channel{Type: constant.ChannelTypeMidjourney, Name: "mj-terminal-evidence", Key: "poll-secret", BaseURL: &upstream.URL, Status: common.ChannelStatusEnabled, Group: "default"}
	require.NoError(t, db.Create(&channel).Error)
	task := model.Midjourney{UserId: 41, Action: "IMAGINE", MjId: "upstream-imagine-41", SubmitTime: time.Now().Add(-time.Minute).UnixMilli(), ChannelId: channel.Id, Status: "SUBMITTED", Progress: "0%", Quota: 37}
	require.NoError(t, db.Create(&task).Error)

	// quota_data is deliberately absent. The receipt insert must roll back with
	// the failed evidence insert, leaving the task pending for a retry.
	runMidjourneyTaskUpdateOnce(context.Background(), nil)
	var afterFailure model.Midjourney
	require.NoError(t, db.First(&afterFailure, task.Id).Error)
	require.Equal(t, "SUBMITTED", afterFailure.Status)
	var deliveries int64
	require.NoError(t, db.Model(&model.TaskUsageDelivery{}).Count(&deliveries).Error)
	require.Zero(t, deliveries)

	require.NoError(t, db.AutoMigrate(&model.QuotaData{}))
	runMidjourneyTaskUpdateOnce(context.Background(), nil)
	runMidjourneyTaskUpdateOnce(context.Background(), nil) // duplicate poll is a no-op
	var completed model.Midjourney
	require.NoError(t, db.First(&completed, task.Id).Error)
	require.Equal(t, "SUCCESS", completed.Status)
	require.Equal(t, "100%", completed.Progress)
	require.NoError(t, db.Model(&model.TaskUsageDelivery{}).Count(&deliveries).Error)
	require.Equal(t, int64(1), deliveries)
	var receipt model.TaskUsageDelivery
	require.NoError(t, db.First(&receipt).Error)
	require.Equal(t, fmt.Sprintf("midjourney:%d", task.Id), receipt.LogicalTaskID)
	var rows []model.QuotaData
	require.NoError(t, db.Find(&rows).Error)
	require.Len(t, rows, 1)
	require.Zero(t, rows[0].Count)
	require.Zero(t, rows[0].CacheTokenStatsVersion, "no MJ cache input evidence is unknown, not guessed")
	require.Equal(t, int32(2), polls.Load(), "the failed transaction retries once; a completed task is not re-polled")
}
