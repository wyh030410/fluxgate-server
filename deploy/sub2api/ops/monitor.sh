#!/usr/bin/env bash
# Health monitor, every 5 minutes from cron (ops/cron.example). Checks:
#   - the three containers are running and healthy (compose healthchecks)
#   - Redis answers PING with its password (alert "redis=..."; the app's auth and rate caches
#     live there, so Redis down is its own alert line, not only an unhealthy container)
#   - GET http://127.0.0.1:18090/health answers 200 (the app, without nginx)
#   - GET $PUBLIC_HEALTH_URL answers 200 (nginx, TLS and the app together; skipped if empty)
#   - root and docker disk below 85 %
#   - the newest database backup is younger than 26 h
#   - nginx rate-limit rejections: 429 lines added to the access log since the last run
#     (error_log is at crit, so limit_req no longer logs there); alert at RATE_LIMIT_ALERT
#     (default 100) or more per run. Skipped when the log is not readable.
# Alerts only on a change (failing -> recovered, or the set of failures changing), so a
# lasting problem posts once, not every 5 minutes. State: $stack/.monitor-state.
set -uo pipefail
source "$(dirname "$0")/lib.sh"
fails=()
for c in fg-sub2api fg-sub2api-postgres fg-sub2api-redis; do
  s=$(docker inspect -f '{{.State.Status}}/{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$c" 2>/dev/null || echo missing)
  [ "$s" = running/healthy ] || fails+=("$c=$s")
done
# the password stays inside the container (its own environment), never on this command line
pong=$(timeout 10 docker exec fg-sub2api-redis sh -c 'REDISCLI_AUTH="$REDIS_PASSWORD" redis-cli ping' 2>/dev/null | tr -d '\r' || true)
[ "$pong" = PONG ] || fails+=("redis=${pong:-no-answer}")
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
acc=$(envval NGINX_ACCESS_LOG); acc=${acc:-/var/log/nginx/access.log}; lim=$(envval RATE_LIMIT_ALERT); lim=${lim:-100}
if [ -r "$acc" ]; then
  off_f="$stack/.monitor-access-offset"; size=$(stat -c %s "$acc"); off=$(cat "$off_f" 2>/dev/null || echo "$size")
  [ "$off" -le "$size" ] 2>/dev/null || off=0      # rotated: start at the top of the new file
  # fg_noquery: ... "METHOD /path PROTO" STATUS ...; the status is the field after the quoted request
  n429=$(tail -c +"$((off + 1))" "$acc" | head -c "$((size - off))" | awk -F'"' '{split($3, a, " "); if (a[1] == 429) n++} END {print n+0}')
  printf '%s\n' "$size" > "$off_f"
  [ "$n429" -lt "$lim" ] || { fails+=("nginx-429>=$lim-per-run"); log "nginx 429 rejections since last run: $n429"; }
fi
state="$stack/.monitor-state"
now=${fails[*]:-ok}
prev=$(cat "$state" 2>/dev/null || echo ok)
if [ "$now" != "$prev" ]; then
  if [ "$now" = ok ]; then bash "$here/alert.sh" monitor RECOVERED "was: $prev"
  else bash "$here/alert.sh" monitor PROBLEM "$now"; fi
  printf '%s\n' "$now" > "$state"
fi
echo "$(date -u +%FT%TZ) monitor: $now"
[ "$now" = ok ]
