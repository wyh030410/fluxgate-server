#!/bin/sh
# Mutation test for route-inventory.sh (N1): each way of adding a root route the
# old gateway.go-only parser missed must fail the inventory check.
#   route-mutation-test.sh SERVER_DIR INVENTORY_FILE      exit 0 when every mutant is caught
set -u
here=$(cd "$(dirname "$0")" && pwd); src=$1; inv=$2; fail=0
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
sh "$here/route-inventory.sh" "$src" "$inv" 2>/dev/null || { echo "mutation test: the unmodified source does not pass" >&2; exit 1; }
mutant() { # name command...
  rm -rf "$w/s"; cp -r "$src" "$w/s"; name=$1; shift
  ( cd "$w/s" && eval "$*" ) || { echo "mutation test: could not apply $name" >&2; fail=1; return; }
  if sh "$here/route-inventory.sh" "$w/s" "$inv" 2>/dev/null; then echo "mutation test: $name NOT caught" >&2; fail=1; else echo "mutation test: $name caught"; fi
}
mutant r.Handle 'printf "\nfunc zzMut(r *gin.Engine) { r.Handle(http.MethodPost, \"/zzmut-handle\", nil) }\n" >> routes/gateway.go'
mutant new-file 'printf "package routes\n\nfunc zzMut2(r *gin.Engine) { r.GET(\"/zzmut-newfile\", nil) }\n" > routes/zz_mutant.go'
mutant receiver 'printf "\nfunc zzMut3(eng *gin.Engine) { eng.Any(\"/zzmut-receiver/*path\", nil) }\n" >> routes/gateway.go'
mutant prefix-v4 'grep -q "\"/api/v3\", \"/v3\", \"/v1\", \"\"" routes/gateway.go && sed -i "s#\"/api/v3\", \"/v3\", \"/v1\", \"\"#\"/api/v3\", \"/v3\", \"/v4\", \"/v1\", \"\"#" routes/gateway.go'
exit $fail
