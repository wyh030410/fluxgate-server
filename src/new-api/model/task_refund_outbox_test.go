package model

import (
	"path/filepath"
	"testing"

	"github.com/glebarez/sqlite"
	"github.com/stretchr/testify/require"
	"gorm.io/gorm"
)

func TestTaskRefundOutboxMigrationKeepsStoresIsolatedAndIdempotent(t *testing.T) {
	dir := t.TempDir()
	mainDB, err := gorm.Open(sqlite.Open(filepath.Join(dir, "main.db")), &gorm.Config{})
	require.NoError(t, err)
	logDB, err := gorm.Open(sqlite.Open(filepath.Join(dir, "log.db")), &gorm.Config{})
	require.NoError(t, err)
	mainSQL, err := mainDB.DB()
	require.NoError(t, err)
	logSQL, err := logDB.DB()
	require.NoError(t, err)
	t.Cleanup(func() {
		_ = mainSQL.Close()
		_ = logSQL.Close()
	})
	require.NoError(t, mainDB.AutoMigrate(&Task{}, &TaskRefundObligation{}, &TaskRefundLogOutbox{}))
	require.NoError(t, mainDB.AutoMigrate(&Task{}, &TaskRefundObligation{}, &TaskRefundLogOutbox{}))
	require.NoError(t, logDB.AutoMigrate(&Log{}, &TaskRefundLogReceipt{}))
	require.NoError(t, logDB.AutoMigrate(&Log{}, &TaskRefundLogReceipt{}))

	task := &Task{TaskID: "preexisting-task", Status: TaskStatusFailure}
	require.NoError(t, mainDB.Create(task).Error)
	require.NoError(t, mainDB.Create(&TaskRefundObligation{RefundID: "refund:1", TaskID: task.ID, Quota: 125000, Reason: "timeout", State: "pending"}).Error)
	require.Error(t, mainDB.Create(&TaskRefundObligation{RefundID: "refund:1", TaskID: task.ID + 1, Quota: 1, Reason: "duplicate", State: "pending"}).Error)
	require.NoError(t, mainDB.Create(&TaskRefundLogOutbox{RefundID: "refund:1", State: "pending"}).Error)
	require.Error(t, mainDB.Create(&TaskRefundLogOutbox{RefundID: "refund:1", State: "pending"}).Error)
	require.NoError(t, logDB.Create(&TaskRefundLogReceipt{RefundID: "refund:1"}).Error)
	require.Error(t, logDB.Create(&TaskRefundLogReceipt{RefundID: "refund:1"}).Error)

	var tasks, obligations, outbox, receipts int64
	require.NoError(t, mainDB.Model(&Task{}).Count(&tasks).Error)
	require.NoError(t, mainDB.Model(&TaskRefundObligation{}).Count(&obligations).Error)
	require.NoError(t, mainDB.Model(&TaskRefundLogOutbox{}).Count(&outbox).Error)
	require.NoError(t, logDB.Model(&TaskRefundLogReceipt{}).Count(&receipts).Error)
	require.Equal(t, int64(1), tasks)
	require.Equal(t, int64(1), obligations)
	require.Equal(t, int64(1), outbox)
	require.Equal(t, int64(1), receipts)
	var mainReceipts int64
	require.Error(t, mainDB.Model(&TaskRefundLogReceipt{}).Count(&mainReceipts).Error)
}
