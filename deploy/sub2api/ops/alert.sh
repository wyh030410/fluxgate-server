#!/usr/bin/env bash
# Post one alert to ALERT_WEBHOOK_URL (the 0600 .env) as JSON:
#   {"host": "...", "check": "...", "state": "...", "time": "<UTC>", "text": "..."}
# Production: the Orca webhook of the release bot, relayed to the owner's chat (PLAN §5).
# No secrets go into the body. Always also writes the line to syslog (tag fluxgate-sub2api),
# so an empty URL still leaves a trace. Without a URL it fails, so that the caller knows nobody was
# told; not when STATUS_FILE is set: then the watcher outside reports the monitor's faults.
#   bash ops/alert.sh <check> <state> "<text>"     e.g. monitor PROBLEM "public-health: failed"
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); stack=${STACK_DIR:-$(dirname "$here")}
check=${1:?check}; state=${2:?state}; text=${3:-}
host=$(hostname -s); now=$(date -u +%FT%TZ)
logger -t fluxgate-sub2api -- "[$host] $check $state: $text" 2>/dev/null || true
envval() { sed -nE "s/^$1=(.*)$/\1/p" "$stack/.env" 2>/dev/null | tail -1; }
url=$(envval ALERT_WEBHOOK_URL)
[ -n "$url" ] || { echo "alert (no webhook configured): $check $state: $text" >&2; [ -n "$(envval STATUS_FILE)" ]; exit; }
j() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr -d '\n\r'; }
body=$(printf '{"host": "%s", "check": "%s", "state": "%s", "time": "%s", "text": "%s"}' \
  "$(j "$host")" "$(j "$check")" "$(j "$state")" "$now" "$(j "$text")")
# the URL is a secret: pass it to curl on stdin as a config line, never on the command line
printf 'url = "%s"\n' "$url" | curl -sS -m 10 -o /dev/null -w '%{http_code}' -K - \
  -H 'Content-Type: application/json' --data-binary "$body" | grep -q '^2' \
  || { echo "alert: webhook post failed" >&2; exit 1; }
