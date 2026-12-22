#!/usr/bin/env bash
# Failure paths of ops/upgrade.sh against a stub `docker` (no containers, no database):
#   1. success                      -> image switched, no rollback, no alert
#   2. snapshot fails               -> old version started again, alert, image unchanged
#   3. new version never healthy    -> rollback.sh --accept-older-snapshot, image back, alerts
#   4. "up -d" fails                -> rollback, image back
# Run: bash ops/test/upgrade-test.sh   (bash, flock, sed; any OS with a POSIX userland)
set -uo pipefail
ops=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/upgrade-test.XXXXXX"); trap 'rm -rf "$T"' EXIT
OLD="weishaw/sub2api:0.2.31@sha256:$(printf 'a%.0s' $(seq 64))"
NEW="weishaw/sub2api:0.2.32@sha256:$(printf 'b%.0s' $(seq 64))"
mkdir -p "$T/bin"
cat > "$T/bin/docker" <<'S'
#!/usr/bin/env bash
# stub: log every call; behaviour from $FAILAT (snapshot|health|up)
echo "docker $*" >> "$STUBLOG"
args="$*"
case "$args" in
  "pull "*) exit 0 ;;
  "image inspect"*) echo sha256:new; exit 0 ;;
  "inspect "*) img=$(sed -nE 's/^SUB2API_IMAGE=(.*)$/\1/p' "$STACK_DIR/.env")
    if [ "$FAILAT" = health ] && [[ "$img" == *0.2.32* ]]; then echo unhealthy; else echo healthy; fi; exit 0 ;;
  *"up -d"*) img=$(sed -nE 's/^SUB2API_IMAGE=(.*)$/\1/p' "$STACK_DIR/.env")
    [ "$FAILAT" = up ] && [[ "$img" == *0.2.32* ]] && exit 1; exit 0 ;;
  *"create database"*) [ "$FAILAT" = snapshot ] && exit 1; exit 0 ;;
  *"select count(*) from pg_database"*) echo 1; exit 0 ;;
  *"select oid from pg_database"*) echo 16384; exit 0 ;;
  *"exec -T postgres psql -U postgres -d sub2api"*) cat >/dev/null; echo 0; exit 0 ;;
  *) exit 0 ;;
esac
S
chmod +x "$T/bin/docker"
cat > "$T/bin/logger" <<'S'
#!/bin/sh
exit 0
S
chmod +x "$T/bin/logger"
pass=0; failn=0
run() { # name failat -> sets rc, out
  rm -rf "$T/stack"; mkdir -p "$T/stack/ops"; cp "$ops"/*.sh "$ops"/*.sql "$T/stack/ops/"
  printf 'SUB2API_IMAGE=%s\nBACKUP_GPG_FPR=X\n' "$OLD" > "$T/stack/.env"; touch "$T/stack/compose.yml"
  # backup.sh is covered by its own checks; here it is a no-op
  printf '#!/usr/bin/env bash\nexit 0\n' > "$T/stack/ops/backup.sh"
  : > "$T/log"
  out=$(PATH="$T/bin:$PATH" STUBLOG="$T/log" FAILAT="$2" STACK_DIR="$T/stack" bash "$T/stack/ops/upgrade.sh" "$NEW" 2>&1); rc=$?
}
check() { if eval "$2"; then echo "ok   $1"; pass=$((pass+1)); else echo "FAIL $1"; printf '%s\n' "$out" | sed 's/^/     /'; failn=$((failn+1)); fi; }
img() { sed -nE 's/^SUB2API_IMAGE=(.*)$/\1/p' "$T/stack/.env"; }

run success none
check "1 success: exit 0, new image, no rollback" '[ $rc = 0 ] && [ "$(img)" = "$NEW" ] && ! grep -q " rollback " "$T/stack/upgrade-history.log"'
run snapshot snapshot
check "2 snapshot fails: exit 1, old image, old version started, alert" '[ $rc = 1 ] && [ "$(img)" = "$OLD" ] && grep -q "compose.* start sub2api" "$T/log" && printf "%s" "$out" | grep -q "alert (no webhook configured): upgrade FAILED: step snapshot"'
run health health
check "3 never healthy: exit 1, rollback with --accept-older-snapshot, image back" '[ $rc = 1 ] && [ "$(img)" = "$OLD" ] && grep -q " rollback mode=full" "$T/stack/upgrade-history.log" && printf "%s" "$out" | grep -q "upgrade ROLLED-BACK"'
run up up
check "4 up -d fails: exit 1, rollback, image back" '[ $rc = 1 ] && [ "$(img)" = "$OLD" ] && grep -q " rollback mode=full" "$T/stack/upgrade-history.log"'
echo "passed $pass, failed $failn"
[ "$failn" = 0 ]
