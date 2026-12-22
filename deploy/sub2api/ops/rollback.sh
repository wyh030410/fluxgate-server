#!/usr/bin/env bash
# Roll back the last upgrade. One command:
#   sudo bash ops/rollback.sh               image AND database back to the pre-upgrade state
#   sudo bash ops/rollback.sh --image-only  image only (when the upgrade ran no migration)
#   sudo bash ops/rollback.sh --accept-older-snapshot
#                                           full rollback even though admin or settings changes
#                                           were made after the snapshot (they will be lost)
# Reads the last "upgrade" line of upgrade-history.log. With the database: the app is
# stopped, the current database is renamed sub2api_failed_<UTC> (kept, not deleted) and the
# snapshot sub2api_pre_<UTC> is renamed back to sub2api. Everything written after the
# upgrade stays only in sub2api_failed_<UTC>. Nothing is dropped.
# A full rollback refuses when the snapshot is older than the newest admin or settings change
# in the live database (ops/admin-change-time.sql), because it would silently undo that
# configuration. Take a backup first (ops/backup.sh manual), then decide: --image-only, or
# --accept-older-snapshot.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
mode=${1:-full}; accept_older=
case "$mode" in full|--image-only) ;; --accept-older-snapshot) mode=full; accept_older=1 ;; *) die "usage: rollback.sh [--image-only | --accept-older-snapshot]" ;; esac
[ "${FLOCK_HELD:-}" = 1 ] || { exec 9>"$stack/.ops.lock"; flock -n 9 || die "another ops command is running"; }
line=$(grep ' upgrade ' "$HISTORY" 2>/dev/null | tail -1) || true
[ -n "$line" ] || die "no upgrade recorded in $HISTORY"
case "$(tail -1 "$HISTORY")" in *" rollback "*) die "the last upgrade was already rolled back; nothing changed" ;; esac
old=$(sed -nE 's/.* old=([^ ]+).*/\1/p' <<<"$line"); snap=$(sed -nE 's/.* snapshot=([^ ]+).*/\1/p' <<<"$line" | tr 'A-Z' 'a-z')
cur=$(envval SUB2API_IMAGE)
if [ "$mode" = full ]; then
  # snapshot names are sub2api_pre_<yyyymmdd>t<hhmmss>z (UTC)
  st=$(sed -nE 's/^sub2api_pre_([0-9]{4})([0-9]{2})([0-9]{2})t([0-9]{2})([0-9]{2})([0-9]{2})z$/\1-\2-\3 \4:\5:\6/p' <<<"$snap")
  [ -n "$st" ] || die "cannot read the time of snapshot '$snap'"
  snap_epoch=$(date -u -d "$st" +%s)
  # checked before the app is stopped, so a missing snapshot changes nothing
  [ "$(psql_su -c "select count(*) from pg_database where datname = '$snap'")" = 1 ] || die "snapshot $snap not found; nothing changed"
  changed=$("${DC[@]}" exec -T postgres psql -U postgres -d sub2api -At -v ON_ERROR_STOP=1 < "$here/admin-change-time.sql") \
    || die "cannot read the last admin change time; nothing changed"
  if [ "${changed:-0}" -gt "$snap_epoch" ] && [ -z "$accept_older" ]; then
    die "snapshot $snap ($st UTC) is older than the last admin or settings change ($(date -u -d "@$changed" +%FT%TZ)); a full rollback would undo it. Nothing changed. Take a backup (ops/backup.sh manual), then use --image-only or --accept-older-snapshot (RUNBOOK section 6)."
  fi
fi
log "rollback ($mode): $cur -> $old${snap:+, database from $snap}"
"${DC[@]}" stop sub2api
ts=$(date -u +%Y%m%dt%H%M%Sz)   # lower case, as postgres stores the names
if [ "$mode" = full ]; then
  [ "$(psql_su -c "select count(*) from pg_database where datname = '$snap'")" = 1 ] || die "snapshot $snap not found; app left stopped"
  psql_su -c "select pg_terminate_backend(pid) from pg_stat_activity where datname in ('sub2api', '$snap') and pid <> pg_backend_pid()" >/dev/null
  psql_su -c "alter database sub2api rename to sub2api_failed_$ts" -c "alter database $snap rename to sub2api" \
    || die "database swap failed; app left stopped"
fi
set_image "$old"
printf '%s rollback mode=%s from=%s to=%s db=%s\n' "$ts" "$mode" "$cur" "$old" "$([ "$mode" = full ] && echo "$snap->sub2api, failed kept as sub2api_failed_$ts" || echo unchanged)" >> "$HISTORY"
"${DC[@]}" up -d sub2api
wait_healthy fg-sub2api 180 || die "rolled-back version not healthy"
log "rollback ok: $old healthy"
