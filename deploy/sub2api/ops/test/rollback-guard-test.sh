#!/usr/bin/env bash
# The full-rollback guard of ops/rollback.sh (QA RUNBOOK-PR50-71c0eb3 findings):
#  A. against a stub `docker` (no containers, no database):
#     1. last admin change older than the snapshot, same database   -> rollback runs
#     2. last admin change newer than the snapshot                  -> refused, nothing stopped
#     3. as 2 with --accept-older-snapshot                          -> rollback runs
#     4. live database replaced after the upgrade (oid differs,
#        e.g. a RUNBOOK section 4 restore), admin changes all older -> refused, nothing stopped
#     5. upgrade line without db_oid= (recorded before the check)   -> refused, nothing stopped
#     6. as 4 with --accept-older-snapshot                          -> rollback runs
#  B. ops/admin-change-time.sql on a real PostgreSQL (needs docker; SQL_TEST=0 skips):
#     settings the app writes itself (claude_code_client_version_synced and others), failed
#     admin requests, admin GETs, the read-only admin POSTs the console sends on page load and user
#     requests do not count; a successful admin PUT does.
# Run: bash ops/test/rollback-guard-test.sh   (CI: .github/workflows/repo-checks.yml; there B is required)
set -uo pipefail
ops=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/rollback-guard-test.XXXXXX"); trap 'rm -rf "$T"; [ -n "${pg:-}" ] && docker rm -f "$pg" >/dev/null 2>&1' EXIT
OLD="weishaw/sub2api:0.2.31@sha256:$(printf 'a%.0s' $(seq 64))"
NEW="weishaw/sub2api:0.2.32@sha256:$(printf 'b%.0s' $(seq 64))"
SNAPTS=20261222t040000z; SNAPEPOCH=$(date -u -d '2026-12-22 04:00:00' +%s)
mkdir -p "$T/bin"
cat > "$T/bin/docker" <<'S'
#!/usr/bin/env bash
# stub: log every call; answers from $CUR_OID and $CHANGED
echo "docker $*" >> "$STUBLOG"
case "$*" in
  "inspect "*) echo healthy; exit 0 ;;
  *"select count(*) from pg_database"*) echo 1; exit 0 ;;
  *"select oid from pg_database"*) echo "$CUR_OID"; exit 0 ;;
  *"exec -T postgres psql -U postgres -d sub2api"*) cat >/dev/null; echo "$CHANGED"; exit 0 ;;
  *) exit 0 ;;
esac
S
chmod +x "$T/bin/docker"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/logger"; chmod +x "$T/bin/logger"
pass=0; failn=0
run() { # name history-suffix cur-oid changed [args] -> rc, out
  rm -rf "$T/stack"; mkdir -p "$T/stack/ops"; cp "$ops"/*.sh "$ops"/*.sql "$T/stack/ops/"
  printf 'SUB2API_IMAGE=%s\nBACKUP_GPG_FPR=X\n' "$NEW" > "$T/stack/.env"; touch "$T/stack/compose.yml"
  printf '%s upgrade old=%s new=%s new_id=sha256:new snapshot=sub2api_pre_%s%s\n' "$SNAPTS" "$OLD" "$NEW" "$SNAPTS" "$2" > "$T/stack/upgrade-history.log"
  : > "$T/log"
  out=$(PATH="$T/bin:$PATH" STUBLOG="$T/log" CUR_OID="$3" CHANGED="$4" STACK_DIR="$T/stack" bash "$T/stack/ops/rollback.sh" ${5:-} 2>&1); rc=$?
}
check() { if eval "$2"; then echo "ok   $1"; pass=$((pass+1)); else echo "FAIL $1"; printf '%s\n' "$out" | sed 's/^/     /'; failn=$((failn+1)); fi; }
img() { sed -nE 's/^SUB2API_IMAGE=(.*)$/\1/p' "$T/stack/.env"; }
ran() { grep -q " rollback mode=full" "$T/stack/upgrade-history.log" && [ "$(img)" = "$OLD" ]; }
untouched() { [ "$rc" = 1 ] && ! grep -q "stop sub2api" "$T/log" && ! grep -q "rename" "$T/log" && [ "$(img)" = "$NEW" ]; }

run older " db_oid=16384" 16384 "$((SNAPEPOCH - 60))|PUT /api/v1/admin/settings"
check "A1 admin change older, same database: rollback runs" '[ $rc = 0 ] && ran'
run newer " db_oid=16384" 16384 "$((SNAPEPOCH + 60))|PUT /api/v1/admin/settings"
check "A2 admin change newer: refused, nothing stopped" 'untouched && printf "%s" "$out" | grep -q "older than the last admin change (PUT /api/v1/admin/settings"'
run newer-accept " db_oid=16384" 16384 "$((SNAPEPOCH + 60))|PUT /api/v1/admin/settings" --accept-older-snapshot
check "A3 admin change newer, --accept-older-snapshot: rollback runs" '[ $rc = 0 ] && ran'
run restored " db_oid=16384" 24576 "$((SNAPEPOCH - 3600))|PUT /api/v1/admin/settings"
check "A4 database replaced after the upgrade (restore): refused, nothing stopped" 'untouched && printf "%s" "$out" | grep -q "not the one the upgrade snapshotted"'
run no-oid "" 16384 "0|-"
check "A5 upgrade line without db_oid: refused, nothing stopped" 'untouched && printf "%s" "$out" | grep -q "oid not recorded"'
run restored-accept " db_oid=16384" 24576 "0|-" --accept-older-snapshot
check "A6 database replaced, --accept-older-snapshot: rollback runs" '[ $rc = 0 ] && ran'

if [ "${SQL_TEST:-1}" = 1 ] && command -v docker >/dev/null 2>&1; then
  img_pg=${PG_IMAGE:-postgres:17-alpine}
  pg=$(docker run -d -e POSTGRES_PASSWORD=x -e POSTGRES_DB=sub2api "$img_pg")
  for _ in $(seq 1 60); do docker exec "$pg" pg_isready -U postgres -d sub2api >/dev/null 2>&1 && break; sleep 1; done; sleep 2
  q() { docker exec -i "$pg" psql -U postgres -d sub2api -At -v ON_ERROR_STOP=1 "$@"; }
  q -q <<'SQL'
create table audit_logs (id bigserial, created_at timestamptz, actor_role text, method text, path text, status_code int);
create table settings (key text primary key, value text, updated_at timestamptz);
insert into audit_logs (created_at, actor_role, method, path, status_code) values
  ('2026-12-22 03:33:07+00', 'admin', 'PUT',  '/api/v1/admin/settings', 200),
  ('2026-12-22 05:00:00+00', 'admin', 'PUT',  '/api/v1/admin/settings', 403),
  ('2026-12-22 05:01:00+00', 'admin', 'GET',  '/api/v1/admin/users', 200),
  ('2026-12-22 05:02:00+00', 'user',  'POST', '/api/v1/keys', 200),
  ('2026-12-22 05:03:00+00', null,    'POST', '/api/v1/auth/login', 200),
  ('2026-12-22 05:04:00+00', 'admin', 'POST', '/api/v1/admin/accounts/today-stats/batch', 200),
  ('2026-12-22 05:05:00+00', 'admin', 'POST', '/api/v1/admin/settings/email-template-preview', 200),
  ('2026-12-22 05:06:00+00', 'admin', 'POST', '/api/v1/admin/dashboard/users-usage', 200);
insert into settings values
  ('claude_code_client_version_synced', '2.1.355', '2026-12-22 06:00:53+00'),
  ('openai_codex_client_version_synced', 'x', '2026-12-22 06:01:00+00'),
  ('default_concurrency', '3', '2026-12-22 03:33:07+00');
SQL
  got=$(q < "$ops/admin-change-time.sql")
  want="$(date -u -d '2026-12-22 03:33:07' +%s)|PUT /api/v1/admin/settings"
  out="got '$got' want '$want'"
  check "B1 app-written settings, failed admin writes, admin GETs, read-only admin POSTs and user requests do not count" '[ "$got" = "$want" ]'
  q -q -c "insert into audit_logs (created_at, actor_role, method, path, status_code) values ('2026-12-22 06:10:00+00', 'admin', 'POST', '/api/v1/admin/users/:id/balance', 200)"
  got=$(q < "$ops/admin-change-time.sql"); want="$(date -u -d '2026-12-22 06:10:00' +%s)|POST /api/v1/admin/users/:id/balance"; out="got '$got' want '$want'"
  check "B2 a successful admin write counts" '[ "$got" = "$want" ]'
  q -q -c "truncate audit_logs"
  got=$(q < "$ops/admin-change-time.sql"); out="got '$got'"
  check "B3 no admin write at all: 0|-" '[ "$got" = "0|-" ]'
elif [ "${SQL_TEST:-1}" = 1 ] && [ -n "${CI:-}" ]; then
  echo "FAIL B: docker is required in CI"; failn=$((failn+1))
else
  echo "skip B (SQL_TEST=0 or no docker)"
fi
echo "passed $pass, failed $failn"
[ "$failn" = 0 ]
