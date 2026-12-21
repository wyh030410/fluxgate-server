#!/usr/bin/env bash
# Isolated restore drill. Runs on a disposable Docker host (never production).
# Reads ONE decrypted pg_dump -Fc stream on stdin, restores it into a throwaway
# Postgres container on an --internal network with no published ports, then
# prints the same counts/totals SQL used at backup time.
#
#   gpg -d <name>.dump.gpg | bash restore-drill.sh <newapi|sub2api> <counts.sql> > restored-counts.txt
#
# The plaintext only exists in the pipe and inside the throwaway container.
# The container (with its anonymous data volume) and the network are always
# removed on exit, also after an error or a signal (security L10: destroy the
# drill data after use); the removal is logged on stderr.
set -Eeuo pipefail
kind=${1:?newapi|sub2api}; sql=${2:?counts sql}
project=${DRILL_PROJECT:-fgdrill95}
net="$project-net"
case "$kind" in
  newapi)  image=postgres:15;        user=root;    db=new-api ;;
  sub2api) image=postgres:17-alpine; user=sub2api; db=sub2api ;;
  *) echo "unknown kind $kind" >&2; exit 2 ;;
esac
ctr="$project-$kind-pg"
docker network inspect "$net" >/dev/null 2>&1 || docker network create --internal "$net" >/dev/null
if docker inspect "$ctr" >/dev/null 2>&1; then echo "$ctr already exists; remove it first" >&2; exit 3; fi
cleanup() {
  local rc=$?
  docker rm -f -v "$ctr" >/dev/null 2>&1 || true
  docker network rm "$net" >/dev/null 2>&1 || true
  if docker inspect "$ctr" >/dev/null 2>&1; then echo "restore-drill: FAILED to remove $ctr" >&2; rc=1
  else echo "restore-drill: removed $ctr (and its volume) and network $net at $(date -u +%FT%TZ), exit $rc" >&2; fi
  exit $rc
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
pw=$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')
docker run -d --name "$ctr" --network "$net" --memory 512m --label "fluxgate.drill=$project" \
  -e POSTGRES_USER="$user" -e POSTGRES_PASSWORD="$pw" -e POSTGRES_DB="$db" "$image" >/dev/null
for i in $(seq 1 60); do docker exec "$ctr" pg_isready -U "$user" -d "$db" -q && break; sleep 1; done
sleep 2
docker exec "$ctr" pg_isready -U "$user" -d "$db" -q
# stdin -> pg_restore. --exit-on-error makes any restore error fatal.
docker exec -i "$ctr" pg_restore -U "$user" -d "$db" --exit-on-error --no-owner --role="$user" >&2
docker exec -i "$ctr" psql -U "$user" -d "$db" -At -F '|' -v ON_ERROR_STOP=1 < "$sql"
