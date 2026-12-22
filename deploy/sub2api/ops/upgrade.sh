#!/usr/bin/env bash
# Upgrade sub2api to a new pinned image. One command:
#   sudo bash ops/upgrade.sh weishaw/sub2api:<version>@sha256:<index digest>
# Steps: check the reference -> pull -> encrypted backup (label pre-upgrade) -> stop the app ->
# snapshot database sub2api_pre_<UTC> (TEMPLATE copy, stays on this host, nothing in plaintext
# files) -> record the old image and the snapshot in upgrade-history.log -> switch
# SUB2API_IMAGE in .env -> start -> wait until healthy. Any failure after the app is stopped
# alerts and ends in a known state: before the image switch the old version starts again;
# after it (including "not healthy within 180 s") ops/rollback.sh runs automatically.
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
# From here on every failure ends in a known state and an alert (QA round 3, item 2):
#   before the image is switched: the database was never touched by the new version, so the
#     old version is started again on it (the snapshot is kept);
#   after the image is switched: ops/rollback.sh puts the image and the database back.
stage=stop
recover() {
  local rc=$?
  trap - ERR EXIT
  [ "$stage" = done ] && exit 0
  case "$stage" in
    stop|snapshot|record)
      log "upgrade failed at step '$stage' (exit $rc): starting the old version again"
      "${DC[@]}" start sub2api || true
      if wait_healthy fg-sub2api 120; then bash "$here/alert.sh" upgrade FAILED "step $stage failed; old version $old running again, nothing else changed" || true
      else bash "$here/alert.sh" upgrade FAILED "step $stage failed and the old version is NOT healthy; act now (RUNBOOK section 6)" || true; fi ;;
    switch|start)
      log "upgrade failed at step '$stage' (exit $rc): rolling back"
      bash "$here/alert.sh" upgrade FAILED "step $stage failed; automatic rollback to $old started" || true
      # The snapshot was taken moments ago with the app stopped: anything newer in the live
      # database was written by the failed version, so the older-snapshot guard does not apply.
      if FLOCK_HELD=1 bash "$here/rollback.sh" --accept-older-snapshot; then
        bash "$here/alert.sh" upgrade ROLLED-BACK "back on $old with the database from $snap" || true
      else
        bash "$here/alert.sh" upgrade FAILED "automatic rollback failed; act now (RUNBOOK section 6)" || true
      fi ;;
  esac
  exit 1
}
trap recover ERR EXIT
"${DC[@]}" stop sub2api
stage=snapshot
psql_su -c "select pg_terminate_backend(pid) from pg_stat_activity where datname = 'sub2api' and pid <> pg_backend_pid()" >/dev/null
psql_su -c "create database $snap template sub2api owner sub2api"
stage=record
# identity of the live database: rollback.sh refuses if it was replaced later (section 4 restore)
db_oid=$(psql_su -c "select oid from pg_database where datname = 'sub2api'")
[[ "$db_oid" =~ ^[0-9]+$ ]] || die "cannot read the oid of database sub2api"
printf '%s upgrade old=%s new=%s new_id=%s snapshot=%s db_oid=%s\n' "$ts" "$old" "$new" "$new_id" "$snap" "$db_oid" >> "$HISTORY"
stage=switch
set_image "$new"
stage=start
"${DC[@]}" up -d sub2api
if ! wait_healthy fg-sub2api 180; then
  log "new version not healthy within 180 s"
  false
fi
stage=done
trap - ERR EXIT
log "upgrade ok: $new healthy; snapshot $snap kept (drop it by hand once the version is proven, RUNBOOK section 5)"
