#!/usr/bin/env bash
# Tests for ops/restore-drill.sh (security S3): a matching .counts file exits 0, a mismatch
# exits non-zero. Needs docker; uses the pinned postgres image from compose.yml and a tiny
# synthetic database (no real data). Everything it creates is removed.
#   bash ops/test/restore-drill-test.sh
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); drill="$here/../restore-drill.sh"
image=$(sed -nE 's/^ *image: (postgres:[^ ]+)$/\1/p' "$here/../../compose.yml" | head -1)
T=$(mktemp -d "${TMPDIR:-/tmp}/drill-test.XXXXXX"); src=fg-drill-test-src-$$
trap 'docker rm -f -v "$src" >/dev/null 2>&1; rm -rf "$T"' EXIT
docker run -d --name "$src" --network none -e POSTGRES_PASSWORD=test-only -e POSTGRES_DB=sub2api "$image" >/dev/null
for _ in $(seq 1 60); do docker exec "$src" pg_isready -U postgres -d sub2api -q 2>/dev/null && break; sleep 1; done; sleep 2
docker exec "$src" psql -U postgres -d sub2api -q -v ON_ERROR_STOP=1 -c "create table a(i int); insert into a select generate_series(1,3); create table b(i int); insert into b values (1);"
docker exec -i "$src" psql -U postgres -d sub2api -At -v ON_ERROR_STOP=1 < "$here/../table-counts.sql" > "$T/good.counts"
sed 's/^a|3$/a|4/' "$T/good.counts" > "$T/bad.counts"
docker exec "$src" pg_dump -U postgres -d sub2api -Fc > "$T/dump"
pass=0; fail=0
run() { # name counts expected(0|nonzero)
  bash "$drill" "$2" < "$T/dump" > "$T/out" 2>&1; local rc=$?
  if { [ "$3" = 0 ] && [ $rc = 0 ]; } || { [ "$3" = nonzero ] && [ $rc != 0 ]; }; then pass=$((pass+1)); echo "ok   $1 (rc=$rc)"
  else fail=$((fail+1)); echo "FAIL $1 (rc=$rc)"; sed 's/^/     /' "$T/out"; fi
  grep -q "restore-drill: removed .* exit $rc" "$T/out" || { fail=$((fail+1)); echo "FAIL $1: cleanup line missing or exit code differs"; }
}
cat "$T/good.counts" | tr '\n' ' '; echo
run "matching counts" "$T/good.counts" 0
run "mismatching counts" "$T/bad.counts" nonzero
left=$(docker ps -a --format '{{.Names}}' | grep -c '^fg-sub2api-restore-drill-' || true)
[ "$left" = 0 ] || { fail=$((fail+1)); echo "FAIL drill containers left: $left"; }
echo "restore-drill tests: pass=$pass fail=$fail"
[ $fail = 0 ]
