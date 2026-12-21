// cutover-import is an isolated, same-process migration command. Plans contain
// identities only; authentication hashes are never decoded, printed or stored
// outside the source read and target transaction.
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

func fail(err error) { fmt.Fprintln(os.Stderr, "cutover import failed:", err); os.Exit(1) }
func main() {
	if len(os.Args)!=3 || (os.Args[1]!="dry-run" && os.Args[1]!="apply") { fmt.Fprintln(os.Stderr,"usage: cutover-import <dry-run|apply> <identity-plan.json>");os.Exit(2) }
	sourceDSN,targetDSN:=os.Getenv("CUTOVER_SOURCE_DSN"),os.Getenv("CUTOVER_TARGET_DSN");if sourceDSN==""||targetDSN==""{fail(fmt.Errorf("CUTOVER_SOURCE_DSN and CUTOVER_TARGET_DSN are required"))}
	b,err:=os.ReadFile(os.Args[2]);if err!=nil{fail(err)};var plans []cutover.UserPlan;if err=json.Unmarshal(b,&plans);err!=nil{fail(err)}
	source,err:=sql.Open("postgres",sourceDSN);if err!=nil{fail(err)};defer source.Close();target,err:=sql.Open("postgres",targetDSN);if err!=nil{fail(err)};defer target.Close()
	r,err:=cutover.ImportUsersFromSource(context.Background(),source,target,plans,os.Args[1]=="dry-run");if err!=nil{fail(err)};fmt.Printf("created=%d skipped=%d\n",r.Created,r.Skipped)
}
