#!/usr/bin/env bash
# Restore drill: run on a machine that holds the backup PRIVATE key, never on the server.
#   gpg -d sub2api-<ts>-<label>.db.dump.gpg | bash ops/restore-drill.sh sub2api-<ts>-<label>.counts
# Restores the decrypted pg_dump stream (stdin only; no plaintext file) into a throwaway
# postgres of the same pinned image on an --internal network with no published port,
# then compares the row count of every table with the .counts file written at backup
# time. Prints the restore time and the comparison; exit 0 only if every count matches.
# The container, its volume and the network are always removed, also on error.
set -Eeuo pipefail
counts=${1:?the .counts file of the backup}
here=$(cd "$(dirname "$0")" && pwd)
image=$(sed -nE 's/^ *image: (postgres:[^ ]+)$/\1/p' "$here/../compose.yml" | head -1)
[ -n "$image" ] || { echo "cannot read the postgres image from compose.yml" >&2; exit 2; }
name=fg-sub2api-restore-drill-$$; net=$name-net
work=$(mktemp -d "${TMPDIR:-/tmp}/restore-drill.XXXXXX")   # counts only, never row content
# one EXIT trap only: the exit code is saved first, then everything is removed (security S3)
cleanup() {
  local rc=$?
  docker rm -f -v "$name" >/dev/null 2>&1 || true
  docker network rm "$net" >/dev/null 2>&1 || true
  rm -rf "$work"
  echo "restore-drill: removed $name and $net at $(date -u +%FT%TZ), exit $rc" >&2
  exit $rc
}
trap cleanup EXIT; trap 'exit 130' INT TERM HUP
docker network create --internal "$net" >/dev/null
pw=$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')
docker run -d --name "$name" --network "$net" -e POSTGRES_PASSWORD="$pw" -e POSTGRES_DB=sub2api "$image" >/dev/null
for _ in $(seq 1 60); do docker exec "$name" pg_isready -U postgres -d sub2api -q 2>/dev/null && break; sleep 1; done
sleep 2; docker exec "$name" pg_isready -U postgres -d sub2api -q
docker exec "$name" psql -U postgres -q -c "create role sub2api nologin" >/dev/null
t0=$(date +%s)
docker exec -i "$name" pg_restore -U postgres -d sub2api --exit-on-error --no-owner --no-privileges --role=postgres
t1=$(date +%s)
docker exec -i "$name" psql -U postgres -d sub2api -At -v ON_ERROR_STOP=1 < "$here/table-counts.sql" > "$work/restored"
tables=$(wc -l < "$counts"); rows=$(awk -F'|' '{s+=$2} END {print s+0}' "$counts")
echo "image: $image"
echo "restore time: $((t1 - t0)) s"
echo "source: $tables tables, $rows rows (from $(basename "$counts"))"
echo "restored: $(wc -l < "$work/restored") tables, $(awk -F'|' '{s+=$2} END {print s+0}' "$work/restored") rows"
if diff <(sort "$counts") <(sort "$work/restored") > "$work/diff"; then
  echo "comparison: all $tables table counts identical"
else
  echo "comparison: DIFFERENT (source < > restored):"; cat "$work/diff"; exit 1
fi
