#!/usr/bin/env bash
# Post one alert line to ALERT_WEBHOOK_URL (.env) as {"text": "..."}: the Slack
# incoming-webhook format, also accepted by most chat webhooks behind a relay.
# Always also writes the line to syslog (tag fluxgate-sub2api), so an empty URL still leaves a trace.
#   bash ops/alert.sh "message"
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd); stack=${STACK_DIR:-$(dirname "$here")}
msg="[$(hostname -s)] ${1:?message}"
logger -t fluxgate-sub2api -- "$msg" 2>/dev/null || true
url=$(sed -nE 's/^ALERT_WEBHOOK_URL=(.*)$/\1/p' "$stack/.env" 2>/dev/null | tail -1)
[ -n "$url" ] || { echo "alert (no webhook configured): $msg" >&2; exit 0; }
body=$(printf '%s' "$msg" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr -d '\n\r')
# the URL is a secret: pass it to curl on stdin as a config line, never on the command line
printf 'url = "%s"\n' "$url" | curl -sS -m 10 -o /dev/null -w '%{http_code}' -K - \
  -H 'Content-Type: application/json' -d "{\"text\": \"$body\"}" | grep -q '^2' \
  || { echo "alert: webhook post failed" >&2; exit 1; }
