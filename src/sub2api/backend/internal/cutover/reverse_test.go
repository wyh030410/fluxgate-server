package cutover

import (
 "context"
 "database/sql"
 "os"
 "testing"
 _ "github.com/lib/pq"
)

func n3db(t *testing.T) *sql.DB { t.Helper(); dsn:=os.Getenv("TEST_POSTGRES_DSN"); if dsn=="" { t.Skip("TEST_POSTGRES_DSN required") }; db,err:=sql.Open("postgres",dsn);if err!=nil{t.Fatal(err)}; t.Cleanup(func(){db.Close()}); return db }
func seedN3(t *testing.T,db *sql.DB){t.Helper();ctx:=context.Background();if err:=PrepareReverseReplay(ctx,db);err!=nil{t.Fatal(err)}; _,err:=db.ExecContext(ctx,`TRUNCATE cutover_reverse_events,cutover_n3_keys,cutover_writer_handoff; INSERT INTO cutover_writer_handoff(source_instance,frozen) VALUES('fixture',true); INSERT INTO cutover_n3_keys(source_instance,account_id,key_ref,quota,groups) VALUES('fixture','acct-a','custom-fixture-key',10,'standard')`);if err!=nil{t.Fatal(err)}}
func TestReverseReplaySuccess(t *testing.T){db:=n3db(t);seedN3(t,db);e:=ReverseEvent{SourceInstance:"fixture",EventID:"evt-1",AccountID:"acct-a",KeyRef:"custom-fixture-key",Kind:"revoke"};if err:=ReverseReplay(context.Background(),db,[]ReverseEvent{e});err!=nil{t.Fatal(err)};d,err:=ReconcileN3(context.Background(),db,[]N3Key{{SourceInstance:"fixture",AccountID:"acct-a",KeyRef:"custom-fixture-key",Quota:10,Groups:"standard",Revoked:true}});if err!=nil||len(d)!=0{t.Fatalf("diff=%v err=%v",d,err)};if err:=CompleteWriterHandoff(context.Background(),db,"fixture",d);err!=nil{t.Fatal(err)}}
func TestReverseReplayDuplicate(t *testing.T){db:=n3db(t);seedN3(t,db);e:=ReverseEvent{SourceInstance:"fixture",EventID:"evt-1",AccountID:"acct-a",KeyRef:"custom-fixture-key",Kind:"revoke"};if err:=ReverseReplay(context.Background(),db,[]ReverseEvent{e,e});err!=nil{t.Fatal(err)};var n int;if err:=db.QueryRow(`SELECT count(*) FROM cutover_reverse_events`).Scan(&n);err!=nil||n!=1{t.Fatalf("events=%d err=%v",n,err)}}
func TestReverseReplayUnsupportedMappingKeepsFrozen(t *testing.T){db:=n3db(t);seedN3(t,db);err:=ReverseReplay(context.Background(),db,[]ReverseEvent{{SourceInstance:"fixture",EventID:"evt-bad",AccountID:"acct-a",KeyRef:"custom-fixture-key",Kind:"tighten",Quota:11,Groups:"standard"}});if err==nil{t.Fatal("expected non-zero unsupported mapping")};var handed bool;if err:=db.QueryRow(`SELECT handed_off FROM cutover_writer_handoff WHERE source_instance='fixture'`).Scan(&handed);err!=nil||handed{t.Fatalf("handoff=%v err=%v",handed,err)};if err:=CompleteWriterHandoff(context.Background(),db,"fixture",[]N3Diff{{AccountID:"acct-a",Field:"quota",Reason:"mismatch"}});err==nil{t.Fatal("diff must block handoff")}}
