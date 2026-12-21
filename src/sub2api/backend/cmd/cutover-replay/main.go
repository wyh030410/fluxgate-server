// cutover-replay is an explicit, isolated cutover command. It is not linked
// into the server startup path.
package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"os"

	"github.com/Wei-Shaw/sub2api/internal/cutover"
	_ "github.com/lib/pq"
)

func die(err error) { fmt.Fprintln(os.Stderr, "cutover replay failed:", err); os.Exit(1) }

func main() {
	if len(os.Args) != 3 || (os.Args[1] != "reverse-replay" && os.Args[1] != "reconcile") { fmt.Fprintln(os.Stderr,"usage: cutover-replay <reverse-replay|reconcile> <restricted.json|source-instance>"); os.Exit(2) }
	dsn:=os.Getenv("CUTOVER_TARGET_DSN"); if dsn=="" { die(fmt.Errorf("CUTOVER_TARGET_DSN is required")) }
	db,err:=sql.Open("postgres",dsn);if err!=nil{die(err)};defer db.Close();ctx:=context.Background()
	if os.Args[1]=="reverse-replay" { b,err:=os.ReadFile(os.Args[2]);if err!=nil{die(err)}; var e []cutover.ReverseEvent;if err=json.Unmarshal(b,&e);err!=nil{die(err)};if err= cutover.ReverseReplay(ctx,db,e);err!=nil{die(err)};fmt.Printf("reverse_replay_events=%d\n",len(e));return }
	sourceDSN:=os.Getenv("CUTOVER_SOURCE_DSN");if sourceDSN==""{die(fmt.Errorf("CUTOVER_SOURCE_DSN is required for reconcile"))};sourceDB,err:=sql.Open("postgres",sourceDSN);if err!=nil{die(err)};defer sourceDB.Close();source,err:=cutover.ReadN3Snapshot(ctx,sourceDB,os.Args[2]);if err!=nil{die(err)};target,err:=cutover.ReadN3Snapshot(ctx,db,os.Args[2]);if err!=nil{die(err)};if err:=cutover.VerifyNewFrozen(ctx,db,os.Args[2]);err!=nil{die(err)};diffs:=cutover.ReconcileN3Snapshots(source,target);for _,d:=range diffs{fmt.Printf("account=%s field=%s reason=%s\n",d.AccountID,d.Field,d.Reason)};if len(diffs)>0{os.Exit(1)};fmt.Println("reconcile_differences=0")
}
