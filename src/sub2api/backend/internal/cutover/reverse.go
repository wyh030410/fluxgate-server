package cutover

// N3 reverse replay is intentionally narrow: it only ever tightens a target
// key.  It is used while the writer hand-off is frozen, never as a general
// account update API.

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strings"
)

type ReverseEvent struct {
	SourceInstance string
	EventID        string // stable source event id; unique per source
	AccountID      string // stable source account id, not an email
	KeyRef         string
	Kind           string // revoke or tighten
	Quota          int64
	Groups         string
}

// PrepareReverseReplay creates only cutover-owned tables. Operators must call
// it explicitly in their isolated target; normal server startup never calls it.
func PrepareReverseReplay(ctx context.Context, db *sql.DB) error {
	if db == nil { return errors.New("cutover target database is required") }
	_, err := db.ExecContext(ctx, `CREATE TABLE IF NOT EXISTS cutover_writer_handoff (source_instance text PRIMARY KEY, frozen boolean NOT NULL DEFAULT true, handed_off boolean NOT NULL DEFAULT false);
CREATE TABLE IF NOT EXISTS cutover_reverse_events (source_instance text NOT NULL, event_id text NOT NULL, account_id text NOT NULL, key_ref text NOT NULL, kind text NOT NULL, PRIMARY KEY(source_instance,event_id));
CREATE TABLE IF NOT EXISTS cutover_n3_keys (source_instance text NOT NULL, account_id text NOT NULL, key_ref text NOT NULL, quota bigint NOT NULL, groups text NOT NULL, revoked boolean NOT NULL DEFAULT false, expires_at text NOT NULL DEFAULT '', models text NOT NULL DEFAULT '', credential_kind text NOT NULL DEFAULT '', PRIMARY KEY(source_instance,key_ref));
CREATE TABLE IF NOT EXISTS cutover_n3_users (source_instance text NOT NULL, account_id text NOT NULL, groups text NOT NULL, concurrency bigint NOT NULL, rpm bigint NOT NULL, subscription text NOT NULL, PRIMARY KEY(source_instance,account_id));
ALTER TABLE cutover_n3_keys ADD COLUMN IF NOT EXISTS expires_at text NOT NULL DEFAULT '';
ALTER TABLE cutover_n3_keys ADD COLUMN IF NOT EXISTS models text NOT NULL DEFAULT '';
ALTER TABLE cutover_n3_keys ADD COLUMN IF NOT EXISTS credential_kind text NOT NULL DEFAULT '';`)
	return err
}

// ReverseReplay applies revocation or a stricter quota/group policy atomically.
// Duplicate events are no-ops. Any unsupported/loosening event aborts the whole
// transaction and leaves the writer frozen.
func ReverseReplay(ctx context.Context, db *sql.DB, events []ReverseEvent) error {
	if db == nil { return errors.New("cutover target database is required") }
	tx, err := db.BeginTx(ctx, nil); if err != nil { return err }; defer tx.Rollback()
	for _, e := range events {
		if e.SourceInstance == "" || e.EventID == "" || e.AccountID == "" || e.KeyRef == "" { return errors.New("reverse event lacks stable source identity") }
		var frozen, handed bool
		if err := tx.QueryRowContext(ctx, `SELECT frozen, handed_off FROM cutover_writer_handoff WHERE source_instance=$1 FOR UPDATE`, e.SourceInstance).Scan(&frozen, &handed); err != nil { return fmt.Errorf("writer state: %w", err) }
		if !frozen || handed { return errors.New("writer handoff is not frozen") }
		var seen bool
		if err := tx.QueryRowContext(ctx, `SELECT EXISTS(SELECT 1 FROM cutover_reverse_events WHERE source_instance=$1 AND event_id=$2)`, e.SourceInstance,e.EventID).Scan(&seen); err != nil { return err }; if seen { continue }
		var account, groups string; var quota int64; var revoked bool
		if err := tx.QueryRowContext(ctx, `SELECT account_id,quota,groups,revoked FROM cutover_n3_keys WHERE source_instance=$1 AND key_ref=$2 FOR UPDATE`, e.SourceInstance,e.KeyRef).Scan(&account,&quota,&groups,&revoked); err != nil { return fmt.Errorf("target key not representable: %w", err) }
		if account != e.AccountID { return errors.New("target key ownership mismatch") }
		switch e.Kind {
		case "revoke": revoked = true
		case "tighten":
			if e.Quota < 0 || e.Quota > quota || strings.TrimSpace(e.Groups) == "" { return errors.New("unsupported or loosening restriction") }
			quota, groups = e.Quota, e.Groups
		default: return errors.New("unsupported reverse event")
		}
		if _,err=tx.ExecContext(ctx,`UPDATE cutover_n3_keys SET quota=$3,groups=$4,revoked=$5 WHERE source_instance=$1 AND key_ref=$2`,e.SourceInstance,e.KeyRef,quota,groups,revoked);err!=nil{return err}
		if _,err=tx.ExecContext(ctx,`INSERT INTO cutover_reverse_events(source_instance,event_id,account_id,key_ref,kind) VALUES($1,$2,$3,$4,$5)`,e.SourceInstance,e.EventID,e.AccountID,e.KeyRef,e.Kind);err!=nil{return err}
	}
	return tx.Commit()
}

type N3Key struct { SourceInstance, AccountID, KeyRef, Groups, ExpiresAt, Models, CredentialKind string; Quota int64; Revoked bool }
type N3User struct { SourceInstance, AccountID, Groups, Subscription string; Concurrency, RPM int64 }
type N3Snapshot struct { Keys []N3Key `json:"keys"`; Users []N3User `json:"users"` }
type N3Diff struct { AccountID, Field, Reason string }

// ReadN3Snapshot intentionally performs SELECT-only reads. Source and target
// callers must use separate database handles provisioned with read-only
// credentials; an importer plan is never accepted as source evidence.
func ReadN3Snapshot(ctx context.Context, db *sql.DB, source string) (N3Snapshot, error) {
	if db == nil || source == "" { return N3Snapshot{}, errors.New("read-only source database and source instance are required") }
	if source != "fluxgate-sub2api-t" { return N3Snapshot{}, errors.New("N3_SOURCE_INSTANCE_MISMATCH") }
	var version, declared string; if err:=db.QueryRowContext(ctx,`SELECT version,source_instance FROM cutover_ro.cutover_n3_interface`).Scan(&version,&declared);err!=nil{return N3Snapshot{},fmt.Errorf("N3_INTERFACE_READ_FAILED: %w",err)};if version!="fluxgate-n3/1"{return N3Snapshot{},errors.New("N3_INTERFACE_VERSION_MISMATCH")};if declared!=source{return N3Snapshot{},errors.New("N3_SOURCE_INSTANCE_MISMATCH")}
	keys, err := db.QueryContext(ctx, `SELECT source_instance,account_id,key_ref,quota,groups,revoked,expires_at,models,credential_kind FROM cutover_ro.cutover_n3_keys WHERE source_instance=$1 ORDER BY account_id,key_ref`, source); if err != nil { return N3Snapshot{}, err }; defer keys.Close()
	var out N3Snapshot; for keys.Next() { var k N3Key; if err:=keys.Scan(&k.SourceInstance,&k.AccountID,&k.KeyRef,&k.Quota,&k.Groups,&k.Revoked,&k.ExpiresAt,&k.Models,&k.CredentialKind);err!=nil{return N3Snapshot{},err};out.Keys=append(out.Keys,k) };if err:=keys.Err();err!=nil{return N3Snapshot{},err}
	users, err := db.QueryContext(ctx, `SELECT source_instance,account_id,groups,concurrency,rpm,subscription FROM cutover_ro.cutover_n3_users WHERE source_instance=$1 ORDER BY account_id`, source); if err != nil { return N3Snapshot{}, err }; defer users.Close()
	for users.Next(){var u N3User;if err:=users.Scan(&u.SourceInstance,&u.AccountID,&u.Groups,&u.Concurrency,&u.RPM,&u.Subscription);err!=nil{return N3Snapshot{},err};out.Users=append(out.Users,u)};if err:=users.Err();err!=nil{return N3Snapshot{},err};return out,nil
}

func ReconcileN3Snapshots(source, target N3Snapshot) []N3Diff {
	keyTarget:=map[string]N3Key{};for _,k:=range target.Keys{keyTarget[k.AccountID+"\x00"+k.KeyRef]=k};var out []N3Diff
	for _,k:=range source.Keys{ got,ok:=keyTarget[k.AccountID+"\x00"+k.KeyRef];if !ok{out=append(out,N3Diff{k.AccountID,"key","missing"});continue}; if got.Quota>k.Quota{out=append(out,N3Diff{k.AccountID,"quota","permission_expanded"})}; if got.Groups!=k.Groups{out=append(out,N3Diff{k.AccountID,"groups","mismatch"})};if got.Revoked!=k.Revoked{out=append(out,N3Diff{k.AccountID,"revoked","mismatch"})};if got.ExpiresAt!=k.ExpiresAt{out=append(out,N3Diff{k.AccountID,"expires_at","mismatch"})};if got.Models!=k.Models{out=append(out,N3Diff{k.AccountID,"models","mismatch"})};if got.CredentialKind!=k.CredentialKind{out=append(out,N3Diff{k.AccountID,"credential_kind","mismatch"})} }
	userTarget:=map[string]N3User{};for _,u:=range target.Users{userTarget[u.AccountID]=u};for _,u:=range source.Users{got,ok:=userTarget[u.AccountID];if !ok{out=append(out,N3Diff{u.AccountID,"user","missing"});continue};if got.Groups!=u.Groups{out=append(out,N3Diff{u.AccountID,"groups","mismatch"})};if got.Concurrency>u.Concurrency{out=append(out,N3Diff{u.AccountID,"concurrency","permission_expanded"})};if got.RPM>u.RPM{out=append(out,N3Diff{u.AccountID,"rpm","permission_expanded"})};if got.Subscription!=u.Subscription{out=append(out,N3Diff{u.AccountID,"subscription","mismatch"})}}
	return out
}

func VerifyNewFrozen(ctx context.Context, db *sql.DB, source string) error { var frozen, handed bool; if err:=db.QueryRowContext(ctx,`SELECT frozen,handed_off FROM cutover_ro.cutover_writer_handoff WHERE source_instance=$1`,source).Scan(&frozen,&handed);err!=nil{return err};if !frozen||handed{return errors.New("writer state is not new_frozen")};return nil }

// ReconcileN3 reads source expectations supplied by the isolated exporter and
// target state independently. It returns identifiers and fields only.
func ReconcileN3(ctx context.Context, db *sql.DB, expected []N3Key) ([]N3Diff,error) {
	if db==nil{return nil,errors.New("cutover target database is required")}; var out []N3Diff
	for _,e:=range expected { var got N3Key
		err:=db.QueryRowContext(ctx,`SELECT account_id,key_ref,quota,groups,revoked,expires_at,models,credential_kind FROM cutover_n3_keys WHERE source_instance=$1 AND key_ref=$2`,e.SourceInstance,e.KeyRef).Scan(&got.AccountID,&got.KeyRef,&got.Quota,&got.Groups,&got.Revoked,&got.ExpiresAt,&got.Models,&got.CredentialKind)
		if errors.Is(err,sql.ErrNoRows){out=append(out,N3Diff{e.AccountID,"key","missing"});continue}; if err!=nil{return nil,err}
		if got.AccountID!=e.AccountID { out=append(out,N3Diff{e.AccountID,"ownership","mismatch"}) }; if got.Quota!=e.Quota { out=append(out,N3Diff{e.AccountID,"quota","mismatch"}) }; if got.Groups!=e.Groups { out=append(out,N3Diff{e.AccountID,"groups","mismatch"}) }; if got.Revoked!=e.Revoked { out=append(out,N3Diff{e.AccountID,"revoked","mismatch"}) }; if got.ExpiresAt!=e.ExpiresAt {out=append(out,N3Diff{e.AccountID,"expires_at","mismatch"})}; if got.Models!=e.Models {out=append(out,N3Diff{e.AccountID,"models","mismatch"})}; if got.CredentialKind!=e.CredentialKind {out=append(out,N3Diff{e.AccountID,"credential_kind","mismatch"})}
	}; return out,nil
}

func ReconcileN3Users(ctx context.Context, db *sql.DB, expected []N3User) ([]N3Diff,error) { var out []N3Diff; for _,e:=range expected { var got N3User; err:=db.QueryRowContext(ctx,`SELECT groups,concurrency,rpm,subscription FROM cutover_n3_users WHERE source_instance=$1 AND account_id=$2`,e.SourceInstance,e.AccountID).Scan(&got.Groups,&got.Concurrency,&got.RPM,&got.Subscription); if errors.Is(err,sql.ErrNoRows){out=append(out,N3Diff{e.AccountID,"user","missing"});continue};if err!=nil{return nil,err};if got.Groups!=e.Groups{out=append(out,N3Diff{e.AccountID,"groups","mismatch"})};if got.Concurrency!=e.Concurrency{out=append(out,N3Diff{e.AccountID,"concurrency","mismatch"})};if got.RPM!=e.RPM{out=append(out,N3Diff{e.AccountID,"rpm","mismatch"})};if got.Subscription!=e.Subscription{out=append(out,N3Diff{e.AccountID,"subscription","mismatch"})} };return out,nil }

func CompleteWriterHandoff(ctx context.Context, db *sql.DB, source string, diffs []N3Diff) error { if len(diffs)>0{return errors.New("reconciliation differences block writer handoff")}; r,err:=db.ExecContext(ctx,`UPDATE cutover_writer_handoff SET handed_off=true WHERE source_instance=$1 AND frozen=true AND handed_off=false`,source);if err!=nil{return err}; n,_:=r.RowsAffected();if n!=1{return errors.New("writer handoff unavailable")};return nil }
