#!/usr/bin/env bash
# Upgrade sub2api to a new pinned image. One command:
#   sudo bash ops/upgrade.sh weishaw/sub2api:<version>@sha256:<index digest>
# Steps: check the reference -> pull -> encrypted backup (label pre-upgrade) -> stop the app ->
# snapshot database sub2api_pre_<UTC> (TEMPLATE copy, stays on this host, nothing in plaintext
# files) -> record the old image and the snapshot in upgrade-history.log -> switch
# SUB2API_IMAGE in .env -> start -> wait until healthy. If the new version is not healthy
# within 180 s, ops/rollback.sh runs automatically (image and database back).
set -euo pipefail
source "$(dirname "$0")/lib.sh"
new=${1:?new image reference}
pinned_ref "$new" || die "not pinned: $new (need weishaw/sub2api:<tag>@sha256:<digest>)"
old=$(envval SUB2API_IMAGE)
[ "$new" != "$old" ] || die "already on $new"
exec 9>"$stack/.ops.lock"; flock -n 9 || die "another ops command is running"
docker pull -q "$new" >/dev/null || die "pull failed: $new"
new_id=$(docker image inspect -f '{{.Id}}' "$new")
log "upgrade: $old -> $new ($new_id)"
FLOCK_HELD=1 bash "$here/backup.sh" pre-upgrade || die "pre-upgrade backup failed; nothing changed"
# database names in lower case: postgres folds unquoted identifiers
ts=$(date -u +%Y%m%dt%H%M%Sz); snap="sub2api_pre_$ts"
"${DC[@]}" stop sub2api
psql_su -c "select pg_terminate_backend(pid) from pg_stat_activity where datname = 'sub2api' and pid <> pg_backend_pid()" >/dev/null
psql_su -c "create database $snap template sub2api owner sub2api" || { "${DC[@]}" start sub2api; die "snapshot failed; old version restarted"; }
printf '%s upgrade old=%s new=%s new_id=%s snapshot=%s\n' "$ts" "$old" "$new" "$new_id" "$snap" >> "$HISTORY"
set_image "$new"
"${DC[@]}" up -d sub2api
if wait_healthy fg-sub2api 180; then
  log "upgrade ok: $new healthy; snapshot $snap kept (drop it by hand once the version is proven, RUNBOOK §5)"
else
  log "new version not healthy: rolling back"
  FLOCK_HELD=1 bash "$here/rollback.sh"
  exit 1
fi
