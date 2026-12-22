#!/usr/bin/env bash
# Health monitor, every 5 minutes from cron (ops/cron.example). Checks:
#   - the three containers are running and healthy (compose healthchecks)
#   - GET http://127.0.0.1:18090/health answers 200 (the app, without nginx)
#   - GET $PUBLIC_HEALTH_URL answers 200 (nginx, TLS and the app together; skipped if empty)
#   - root and docker disk below 85 %
#   - the newest database backup is younger than 26 h
# Alerts only on a change (failing -> recovered, or the set of failures changing), so a
# lasting problem posts once, not every 5 minutes. State: $stack/.monitor-state.
set -uo pipefail
source "$(dirname "$0")/lib.sh"
fails=()
for c in fg-sub2api fg-sub2api-postgres fg-sub2api-redis; do
  s=$(docker inspect -f '{{.State.Status}}/{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$c" 2>/dev/null || echo missing)
  [ "$s" = running/healthy ] || fails+=("$c=$s")
done
code=$(curl -s -m 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:18090/health || true)
[ "$code" = 200 ] || fails+=("local-health=$code")
pub=$(envval PUBLIC_HEALTH_URL)
if [ -n "$pub" ]; then
  code=$(curl -s -m 15 -o /dev/null -w '%{http_code}' "$pub" || true)
  [ "$code" = 200 ] || fails+=("public-health=$code")
fi
for m in / /var/lib/docker; do
  [ -d "$m" ] || continue
  u=$(df -P "$m" | awk 'NR==2 {gsub("%", "", $5); print $5}')
  [ "${u:-0}" -lt 85 ] || fails+=("disk $m=${u}%")
done
dir=$(envval BACKUP_DIR); dir=${dir:-/var/backups/fluxgate-sub2api}
newest=$(ls -1t "$dir"/sub2api-*.db.dump.gpg 2>/dev/null | head -1)
if [ -z "$newest" ]; then fails+=("no backup in $dir")
else
  age=$(( ($(date +%s) - $(stat -c %Y "$newest")) / 3600 ))
  [ "$age" -lt 26 ] || fails+=("newest backup ${age} h old")
fi
state="$stack/.monitor-state"
now=${fails[*]:-ok}
prev=$(cat "$state" 2>/dev/null || echo ok)
if [ "$now" != "$prev" ]; then
  if [ "$now" = ok ]; then bash "$here/alert.sh" "sub2api RECOVERED (was: $prev)"
  else bash "$here/alert.sh" "sub2api PROBLEM: $now"; fi
  printf '%s\n' "$now" > "$state"
fi
echo "$(date -u +%FT%TZ) monitor: $now"
[ "$now" = ok ]
