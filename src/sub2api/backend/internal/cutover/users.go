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

// ImportUsersFromSource is the approved same-process path for the isolated
// rehearsal: source is SELECT-only, the current bcrypt record is held only in
// a local variable, and target user plus receipt commit in one transaction.
// It deliberately has no plan field, log field, or return field for the hash.
func ImportUsersFromSource(ctx context.Context, source, target *sql.DB, plans []UserPlan, dryRun bool) (UserResult, error) {
	if source == nil || target == nil { return UserResult{}, errors.New("cutover source and target databases are required") }
	tx, err := target.BeginTx(ctx, nil); if err != nil { return UserResult{}, err }; defer tx.Rollback(); result:=UserResult{}
	for _, plan:=range plans { if plan.SourceInstance==""||plan.SourceID<=0||plan.SourceRef==""||plan.Fingerprint=="" { return UserResult{},errors.New("invalid cutover identity plan") }
		// A missing authority record is never interpreted as an ordinary password
		// account. The approved source view must prove password eligibility and
		// absence/preservation of TOTP and OAuth-only restrictions.
		const trustedSource = "fluxgate-newapi-n-old"
		const receiptSource = "new-api"
		if plan.SourceInstance != trustedSource { return UserResult{},fmt.Errorf("untrusted source instance") }
		rows, err:=source.QueryContext(ctx,`SELECT account_enabled,soft_deleted,has_password,password_login_switch,password_eligible,totp_enabled,totp_locked,passkey_enrolled,oauth_bindings,oauth_state_known,oauth_only,oauth_login_available FROM public.cutover_source_auth_state WHERE source_instance=$1 AND user_id=$2`,trustedSource,plan.SourceID);if err!=nil{return UserResult{},fmt.Errorf("read source authentication eligibility: %w",err)}
		var enabled,deleted,hasPassword,switchOn,eligible,totp,locked,passkey,oauthKnown,oauthOnly,oauthAvailable sql.NullBool;var bindings sql.NullInt64
		if !rows.Next(){rows.Close();return UserResult{},fmt.Errorf("source authentication eligibility is missing")};if err:=rows.Scan(&enabled,&deleted,&hasPassword,&switchOn,&eligible,&totp,&locked,&passkey,&bindings,&oauthKnown,&oauthOnly,&oauthAvailable);err!=nil{rows.Close();return UserResult{},fmt.Errorf("read source authentication eligibility: %w",err)};if rows.Next(){rows.Close();return UserResult{},fmt.Errorf("source authentication eligibility is ambiguous")};if err:=rows.Err();err!=nil{rows.Close();return UserResult{},fmt.Errorf("read source authentication eligibility: %w",err)};rows.Close()
		// Account state gates credential evaluation: a disabled, deleted or
		// unknown account cannot become eligible merely because OAuth is enabled.
		if !enabled.Valid || !deleted.Valid { return UserResult{},fmt.Errorf("source account state is unknown") }
		if !enabled.Bool || deleted.Bool { return UserResult{},fmt.Errorf("source account is not importable") }
		if !hasPassword.Valid||!switchOn.Valid||!eligible.Valid||!totp.Valid||!locked.Valid||!passkey.Valid||!bindings.Valid||!oauthKnown.Valid||!oauthOnly.Valid||!oauthAvailable.Valid{return UserResult{},fmt.Errorf("source authentication eligibility is unknown")};if !hasPassword.Bool||!switchOn.Bool||!eligible.Bool||totp.Bool||locked.Bool||passkey.Bool||!oauthKnown.Bool||oauthOnly.Bool { return UserResult{},fmt.Errorf("source authentication restrictions cannot be preserved") }
		var email, username, password string; var status int
		if err:=source.QueryRowContext(ctx,`SELECT COALESCE(email,''), COALESCE(username,''), password, status FROM users WHERE id=$1`,plan.SourceID).Scan(&email,&username,&password,&status);err!=nil{return UserResult{},fmt.Errorf("read source user %d: %w",plan.SourceID,err)}
		if username==""||password=="" {return UserResult{},fmt.Errorf("source user %d lacks current compatible credential",plan.SourceID)}
		var targetID int64;err:=tx.QueryRowContext(ctx,`SELECT target_id FROM cutover_import_receipts WHERE source_instance=$1 AND entity_type='user' AND source_id=$2`,receiptSource,plan.SourceID).Scan(&targetID);if err==nil{result.Skipped++;continue};if !errors.Is(err,sql.ErrNoRows){return UserResult{},err};if dryRun{result.Created++;continue}
		state:="active";if status!=1{state="disabled"};err=tx.QueryRowContext(ctx,`INSERT INTO users(email,password_hash,username,notes,role,balance,status,concurrency,signup_source,created_at,updated_at) VALUES(NULLIF($1,''),$2,$3,$4,'user',0,$5,5,'email',NOW(),NOW()) RETURNING id`,email,password,username,"new-api:"+fmt.Sprint(plan.SourceID),state).Scan(&targetID);if err!=nil{return UserResult{},err};if _,err=tx.ExecContext(ctx,`INSERT INTO cutover_import_receipts(source_instance,entity_type,source_id,target_id,fingerprint) VALUES($1,'user',$2,$3,$4)`,receiptSource,plan.SourceID,targetID,plan.Fingerprint);err!=nil{return UserResult{},err};result.Created++
	};if dryRun{return result,nil};if err:=tx.Commit();err!=nil{return UserResult{},err};return result,nil
}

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
