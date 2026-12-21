// Package cutover imports restricted migration plans into an isolated Sub2API database.
package cutover

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
)

type UserPlan struct { SourceInstance, SourceRef, Fingerprint, Email, Username, Status string; SourceID int64 }
type UserResult struct { Created, Skipped int; MissingReceipts []string }

// ImportUsers writes users and their receipts atomically. It deliberately imports
// no balance, credential, group, or privileged role; those require a separately
// approved mapping. dryRun validates the plan without changing the target.
func ImportUsers(ctx context.Context, db *sql.DB, users []UserPlan, dryRun bool) (UserResult, error) {
	if db == nil { return UserResult{}, errors.New("cutover target database is required") }
	tx, err := db.BeginTx(ctx, nil); if err != nil { return UserResult{}, err }
	defer tx.Rollback()
	result := UserResult{}
	for _, user := range users {
		if user.SourceInstance == "" || user.SourceRef == "" || user.SourceID <= 0 || user.Fingerprint == "" || user.Email == "" { return UserResult{}, fmt.Errorf("invalid cutover user plan") }
		if user.Status != "active" && user.Status != "disabled" { return UserResult{}, fmt.Errorf("unsupported user status %q", user.Status) }
		var targetID int64
		err := tx.QueryRowContext(ctx, `SELECT target_id FROM cutover_import_receipts WHERE source_instance=$1 AND entity_type='user' AND source_id=$2`, user.SourceInstance, user.SourceID).Scan(&targetID)
		if err == nil {
			var exists bool
			if err := tx.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM users WHERE id=$1)`, targetID).Scan(&exists); err != nil { return UserResult{}, err }
			if !exists { result.MissingReceipts = append(result.MissingReceipts, user.SourceRef); continue }
			result.Skipped++; continue
		}
		if !errors.Is(err, sql.ErrNoRows) { return UserResult{}, err }
		if dryRun { result.Created++; continue }
		// Password login is disabled until the target issues a credential. Never
		// copy source password hashes or elevate roles during a cutover.
		err = tx.QueryRowContext(ctx, `INSERT INTO users (email,password_hash,username,notes,role,balance,status,concurrency,signup_source,created_at,updated_at) VALUES (NULLIF($1,''),$2,$3,$4,'user',0,$5,5,'email',NOW(),NOW()) RETURNING id`, user.Email, "cutover-login-disabled", user.Username, "new-api:"+fmt.Sprint(user.SourceID), user.Status).Scan(&targetID)
		if err != nil { return UserResult{}, err }
		if _, err = tx.ExecContext(ctx, `INSERT INTO cutover_import_receipts (source_instance,entity_type,source_id,target_id,fingerprint) VALUES ($1,'user',$2,$3,$4)`, user.SourceInstance, user.SourceID, targetID, user.Fingerprint); err != nil { return UserResult{}, err }
		result.Created++
	}
	if dryRun { return result, nil }
	if err := tx.Commit(); err != nil { return UserResult{}, err }
	return result, nil
}
