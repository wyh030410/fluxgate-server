#!/usr/bin/env bash
# Health monitor, every 5 minutes from cron (ops/cron.example). Checks:
#   - the three containers are running and healthy (compose healthchecks)
#   - Redis answers PING with its password (alert "redis: no answer"; the app's auth and rate caches
#     live there, so Redis down is its own alert line, not only an unhealthy container)
#   - GET http://127.0.0.1:18090/health answers 200 (the app, without nginx)
#   - GET $PUBLIC_HEALTH_URL answers 200 (nginx, TLS and the app together; skipped if empty)
#   - root and docker disk below 85 %
#   - the newest database backup is younger than 26 h
#   - nginx rate-limit rejections: 429 lines added to the access log since the last run
#     (error_log is at crit, so limit_req no longer logs there); alert at RATE_LIMIT_ALERT
#     (default 100) or more per run. Skipped when the log is not readable.
#   - 5xx answers on /v1/messages in the same lines: alert at MESSAGES_5XX_ALERT (default 20) or
#     more per run that are also at least MESSAGES_5XX_SHARE percent (default 20) of its requests
#   - the upstream accounts, their groups and proxies (ops/upstream-state.sql, read-only)
#   - the certificate served at PUBLIC_HEALTH_URL is valid for 21 more days
#   - the workstation logged in for the off-site copy within 72 h (journal of sshd; skipped if
#     BACKUP_PULL_GROUP is empty). State: $stack/.monitor-offsite
# What each text means and what to do first: RUNBOOK section 8. A text never holds a value that
# moves while the fault lasts (age, percentage, container state, HTTP code): a changed text counts
# as a new fault. The value is in the output of the run.
# Alerts on a change (failing -> recovered, or the set of failures changing), and again every
# 6 hours while a fault lasts. State: $stack/.monitor-state, written only when the alert went
# out, so a failed one is tried again by the next run.
# STATUS_FILE (empty = off): each run ends by writing {"state":"ok"|"problem","time":"<UTC>"} there
# for the watcher outside (.github/workflows/uptime.yml). The file is public: nothing else goes in.
# It stays at "problem" for 30 minutes after the last run with a fault, because the watcher looks only
# every 10 minutes or later. State: $stack/.monitor-last-fault
set -uo pipefail
source "$(dirname "$0")/lib.sh"
fails=()
for c in fg-sub2api fg-sub2api-postgres fg-sub2api-redis; do
  s=$(docker inspect -f '{{.State.Status}}/{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$c" 2>/dev/null || echo missing)
  [ "$s" = running/healthy ] || { fails+=("$c: not healthy"); log "container $c: $s"; }
done
# the password stays inside the container (its own environment), never on this command line
pong=$(timeout 10 docker exec fg-sub2api-redis sh -c 'REDISCLI_AUTH="$REDIS_PASSWORD" redis-cli ping' 2>/dev/null | tr -d '\r' || true)
[ "$pong" = PONG ] || { fails+=("redis: no answer"); log "redis PING: ${pong:-nothing}"; }
code=$(curl -s -m 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:18090/health || true)
[ "$code" = 200 ] || { fails+=("local-health: failed"); log "local health: HTTP $code"; }
pub=$(envval PUBLIC_HEALTH_URL)
if [ -n "$pub" ]; then
  code=$(curl -s -m 15 -o /dev/null -w '%{http_code}' "$pub" || true)
  [ "$code" = 200 ] || { fails+=("public-health: failed"); log "public health: HTTP $code"; }
fi
for m in / /var/lib/docker; do
  [ -d "$m" ] || continue
  u=$(df -P "$m" | awk 'NR==2 {gsub("%", "", $5); print $5}')
  [ "${u:-0}" -lt 85 ] || { fails+=("disk $m>=85%"); log "disk $m: ${u}%"; }
done
dir=$(envval BACKUP_DIR); dir=${dir:-/var/backups/fluxgate-sub2api}
newest=$(ls -1t "$dir"/sub2api-*.db.dump.gpg 2>/dev/null | head -1)
if [ -z "$newest" ]; then fails+=("no backup in $dir")
else
  age=$(( ($(date +%s) - $(stat -c %Y "$newest")) / 3600 ))
  [ "$age" -lt 26 ] || { fails+=("newest backup older than 26 h"); log "newest backup: $age h old"; }
fi
acc=$(envval NGINX_ACCESS_LOG); acc=${acc:-/var/log/nginx/access.log}; lim=$(envval RATE_LIMIT_ALERT); lim=${lim:-100}
lim5=$(envval MESSAGES_5XX_ALERT); lim5=${lim5:-20}; share5=$(envval MESSAGES_5XX_SHARE); share5=${share5:-20}
if [ -r "$acc" ]; then
  off_f="$stack/.monitor-access-offset"; size=$(stat -c %s "$acc"); off=$(cat "$off_f" 2>/dev/null || echo "$size")
  [ "$off" -le "$size" ] 2>/dev/null || off=0      # rotated: start at the top of the new file
  # fg_noquery: ... "METHOD /path PROTO" STATUS ...; the status is the field after the quoted request
  read -r n429 nmsg n5xx < <(tail -c +"$((off + 1))" "$acc" | head -c "$((size - off))" | awk -F'"' '
    {split($3, a, " "); split($2, r, " "); if (a[1] == 429) n++}
    r[2] == "/v1/messages" {m++; if (a[1] ~ /^5[0-9][0-9]$/) e++}
    END {print n+0, m+0, e+0}')
  printf '%s\n' "$size" > "$off_f"
  [ "$n429" -lt "$lim" ] || { fails+=("nginx-429>=$lim-per-run"); log "nginx 429 rejections since last run: $n429"; }
  if [ "$n5xx" -ge "$lim5" ] && [ $((n5xx * 100)) -ge $((nmsg * share5)) ]; then
    fails+=("messages-5xx>=$lim5-per-run"); log "5xx on /v1/messages since last run: $n5xx of $nmsg"
  fi
fi
# upstream accounts, groups and proxies; the backup role can only read
up=$(timeout 20 docker exec -i -e PGOPTIONS='-c default_transaction_read_only=on -c statement_timeout=10000' fg-sub2api-postgres \
  psql -U sub2api_backup -d sub2api -At -v ON_ERROR_STOP=1 < "$here/upstream-state.sql" 2>/dev/null | tr -d '\r')
if [[ "$up" =~ ^[tf]\|[tf]\|[tf]\|[tf]$ ]]; then
  IFS='|' read -r nogroup errored paused proxy <<< "$up"
  [ "$nogroup" = f ] || fails+=("upstream: a group has no usable account")
  [ "$errored" = f ] || fails+=("upstream: an account is in status error")
  [ "$paused" = f ] || fails+=("upstream: every account of a group is limited or paused")
  [ "$proxy" = f ] || fails+=("upstream: the proxy of an account is missing, off or expired")
else fails+=("upstream: check failed"); fi
# the certificate visitors get
if [[ "$pub" =~ ^https://([A-Za-z0-9.-]+)(:([0-9]+))?(/|$) ]]; then
  name=${BASH_REMATCH[1]}
  cert=$(timeout 15 openssl s_client -connect "$name:${BASH_REMATCH[3]:-443}" -servername "$name" </dev/null 2>/dev/null || true)
  if [[ "$cert" != *"BEGIN CERTIFICATE"* ]]; then fails+=("certificate: check failed")
  else printf '%s\n' "$cert" | openssl x509 -noout -checkend $((21 * 86400)) >/dev/null 2>&1 || fails+=("certificate ends within 21 days"); fi
fi
# off-site copy. The file holds: time of the last login seen, time up to which the journal was read.
# With no login in the journal yet, the 72 h start at the first run.
off_f="$stack/.monitor-offsite"
if [ -n "$(envval BACKUP_PULL_GROUP)" ]; then
  t=$(date +%s); seen=; upto=
  read -r seen upto 2>/dev/null < "$off_f" || true
  [[ "$seen $upto" =~ ^[0-9]+\ [0-9]+$ ]] || { seen=$t; upto=$((t - 72 * 3600)); first=1; }
  if j=$(set -o pipefail; timeout 30 journalctl -q --no-pager -o short-unix --since "@$upto" _COMM=sshd + _COMM=sshd-session 2>/dev/null \
      | awk '$3 ~ /^sshd(-session)?\[[0-9]+\]:$/ && $4 == "Accepted" && $5 == "publickey" && $6 == "for" && $7 == "fluxgate-pull" {split($1, s, "."); l = s[1]} END {print l}'); then
    [[ "$j" =~ ^[0-9]+$ ]] && { [ "${first:-0}" = 1 ] || [ "$j" -gt "$seen" ]; } && seen=$j
    printf '%s %s\n' "$seen" "$t" > "$off_f"
    [ $((t - seen)) -le $((72 * 3600)) ] || fails+=("no off-site copy fetched for 72 h")
  else fails+=("off-site copy: check failed"); fi
else rm -f "$off_f"; fi
state="$stack/.monitor-state"
now=$(IFS=';'; printf '%s' "${fails[*]:-ok}"); now=${now//;/; }
prev=$(cat "$state" 2>/dev/null || echo ok)
again=0
if [ "$now" != ok ] && [ "$now" = "$prev" ]; then # 5 min less than 6 h: cron runs are not to the second
  [ $(($(date +%s) - $(stat -c %Y "$state"))) -lt $((6 * 3600 - 300)) ] || again=1
fi
if [ "$now" != "$prev" ] || [ "$again" = 1 ]; then
  if [ "$now" = ok ]; then bash "$here/alert.sh" monitor RECOVERED "was: $prev"
  else bash "$here/alert.sh" monitor PROBLEM "$now"; fi && printf '%s\n' "$now" > "$state"
fi
echo "$(date -u +%FT%TZ) monitor: $now"
sf=$(envval STATUS_FILE)
if [ -n "$sf" ]; then
  last_f="$stack/.monitor-last-fault"; t=$(date +%s); coarse=ok
  if [ "$now" != ok ]; then coarse=problem; printf '%s\n' "$t" > "$last_f"
  else
    last=$(cat "$last_f" 2>/dev/null || true)
    if [[ "$last" =~ ^[0-9]+$ ]] && [ "$last" -le "$t" ] && [ $((t - last)) -lt 1800 ]; then
      coarse=problem; log "public state: problem until 30 minutes after the last fault"
    else rm -f "$last_f"; fi
  fi
  tmp=$(mktemp "$sf.XXXXXX") && printf '{"state":"%s","time":"%s"}\n' "$coarse" "$(date -u +%FT%TZ)" > "$tmp" \
    && chmod 0644 "$tmp" && mv -f "$tmp" "$sf" || { rm -f "$tmp"; log "cannot write STATUS_FILE" >&2; }
fi
[ "$now" = ok ]
