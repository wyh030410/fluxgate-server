#!/usr/bin/env bash
# Drill stand-in for scripts/backup-db.sh (same output contract). Synthetic data, so the
# dump is hashed and discarded: nothing is written to disk, encrypted or not.
#   backup-drill.sh <label> <pubkey> <fingerprint>
set -Eeuo pipefail
dump() { # name pg user db
  local h b a
  b=$(docker exec -i "$2" psql -U "$3" -d "$4" -At -c "select count(*) from information_schema.tables where table_schema='public'")
  h=$(docker exec "$2" pg_dump -U "$3" -d "$4" -Fc --serializable-deferrable | sha256sum | cut -d' ' -f1)
  a=$(docker exec -i "$2" psql -U "$3" -d "$4" -At -c "select count(*) from information_schema.tables where table_schema='public'")
  echo "$1 consistent=$([ "$b" = "$a" ] && echo yes || echo CHANGED) created=$(date -u +%Y%m%dT%H%M%SZ) plain_sha256=$h"
}
echo "label=$1 (drill: hashed, not stored)"
dump newapi fgcut95-newapi-pg root new-api
dump sub2api fgcut95-sub2api-pg sub2api sub2api
echo "BACKUP_DIR=none (drill)"
