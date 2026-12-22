#!/usr/bin/env bash
# Roll back the last upgrade. One command:
#   sudo bash ops/rollback.sh               image AND database back to the pre-upgrade state
#   sudo bash ops/rollback.sh --image-only  image only (when the upgrade ran no migration)
# Reads the last "upgrade" line of upgrade-history.log. With the database: the app is
# stopped, the current database is renamed sub2api_failed_<UTC> (kept, not deleted) and the
# snapshot sub2api_pre_<UTC> is renamed back to sub2api. Everything written after the
# upgrade stays only in sub2api_failed_<UTC>. Nothing is dropped.
set -euo pipefail
source "$(dirname "$0")/lib.sh"
mode=${1:-full}
case "$mode" in full|--image-only) ;; *) die "usage: rollback.sh [--image-only]" ;; esac
[ "${FLOCK_HELD:-}" = 1 ] || { exec 9>"$stack/.ops.lock"; flock -n 9 || die "another ops command is running"; }
line=$(grep ' upgrade ' "$HISTORY" 2>/dev/null | tail -1) || true
[ -n "$line" ] || die "no upgrade recorded in $HISTORY"
case "$(tail -1 "$HISTORY")" in *" rollback "*) die "the last upgrade was already rolled back; nothing changed" ;; esac
old=$(sed -nE 's/.* old=([^ ]+).*/\1/p' <<<"$line"); snap=$(sed -nE 's/.* snapshot=([^ ]+).*/\1/p' <<<"$line" | tr 'A-Z' 'a-z')
cur=$(envval SUB2API_IMAGE)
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
