#!/bin/sh
# Old-client and URL-hygiene checks for fluxgate.tech after the switch (desktop PR #37, web,
# QA 2026-12-22, credential control 4). Read-only: GETs, plus POSTs that nginx answers itself.
#   sh compat-check.sh <base-url> [curl args...]
#   1. /oauth/desktop/authorize, with and without the old client's query string: 200,
#      text/html; charset=utf-8, exactly one CSP and it pins the page's style hash, nosniff,
#      no-store, no Location, and the body is byte-for-byte compat/desktop-upgrade.html.
#   2. POST /api/v1/desktop/token answers 401 (the old client clears its session).
#   3. /pricing and /pricing/ answer 404 with no Location; redirects are relative (no port).
#   4. A credential in the query string of an API route is refused with 400 and the fixed body
#      {"error":"credentials_in_query"} before proxying: names like key, KEY, key[], and any
#      parameter name with a percent sign (k%65y=); monkey=1 is not refused.
#   5. Canaries in query strings that nginx does NOT refuse, on paths that error: a 413
#      (declared 200 MB body) on an OAuth callback (code, state) and on /reset-password?token=,
#      plain GETs of both, and, with FORCE_502_PATH set, a path whose upstream fails (502).
#   6. With NGINX_LOGS_CMD set (a command that prints access.log and error.log), every canary
#      above appears 0 times in the logs (error_log is crit on every server block; the access
#      log has no query string).
#   7. With FIFO_PATH set (a test-only FIFO under a static location), one request-scoped crit
#      message ("is not a regular file") is triggered with its own canary: that message still
#      carries the request line. Reported as the known residual (PLAN section 17), not a failure.
#   8. The console (/login) carries nginx's second CSP (script-src 'self' 'unsafe-inline';
#      no third-party host) next to sub2api's nonce CSP, and no airwallex host appears in it
#      (coco 2026-12-22: Airwallex blocked; sub2api's own CSP still lists it, the browser
#      enforces both, so the load is refused).
# Exit 1 on any mismatch.
set -u
base=${1:?base url}; shift
here=$(cd "$(dirname "$0")" && pwd)
page="$here/../../deploy/sub2api-cutover/compat/desktop-upgrade.html"
want_sha=$(sha256sum "$page" | cut -d' ' -f1)
style_hash="sha256-sEZNajZcALFHPQv9e/UVJVOJpc2nJf5hOfyKfV/GFhA="
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail=0
req() { m=$1; p=$2; shift 2; curl -sS -o "$tmp/b" -D "$tmp/h0" -X "$m" --max-time 20 "$@" "$base$p" >/dev/null 2>&1
  tr -d '\r' < "$tmp/h0" > "$tmp/h"; sed -n '1s/^HTTP\/[0-9.]* \([0-9]*\).*/\1/p' "$tmp/h"; }
hcount() { grep -ci "^$1:" "$tmp/h"; }
hval() { grep -i "^$1:" "$tmp/h" | head -1 | sed 's/^[^:]*: *//'; }
ok() { echo "ok   $*"; }
no() { echo "FAIL $*"; fail=1; }

for q in "" "?client_id=fluxgate-agent&redirect_uri=http%3A%2F%2F127.0.0.1%3A53682%2Fcallback&code_challenge=QA4-CANARY-cc&code_challenge_method=S256&state=x"; do
  p="/oauth/desktop/authorize$q"; s=$(req GET "$p" "$@")
  sha=$(sha256sum "$tmp/b" | cut -d' ' -f1)
  ct=$(hval content-type); csp=$(hval content-security-policy)
  if [ "$s" = 200 ] && [ "$ct" = "text/html; charset=utf-8" ] && [ "$(hcount content-security-policy)" = 1 ] \
     && [ "$(hcount content-security-policy-report-only)" = 0 ] && echo "$csp" | grep -qF "style-src '$style_hash'" \
     && [ "$(hcount location)" = 0 ] && [ "$sha" = "$want_sha" ] \
     && [ "$(hval x-content-type-options)" = nosniff ] && [ "$(hval cache-control)" = no-store ]; then
    ok "GET ${p%%\?*}${q:+?<old client query>} 200 static discontinued notice, one CSP with the style hash, sha256 matches"
  else
    no "GET $p: status=$s type='$ct' csp_headers=$(hcount content-security-policy) location=$(hcount location) sha=$sha want=$want_sha nosniff='$(hval x-content-type-options)' cache='$(hval cache-control)'"
  fi
done

s=$(req POST /api/v1/desktop/token "$@")
[ "$s" = 401 ] && grep -q unauthorized "$tmp/b" && ok "POST /api/v1/desktop/token 401" || no "POST /api/v1/desktop/token: status=$s"

for p in /pricing /pricing/ /pricing/x; do
  s=$(req GET "$p" "$@")
  [ "$s" = 404 ] && [ "$(hcount location)" = 0 ] && ok "GET $p 404, no Location" || no "GET $p: status=$s location='$(hval location)'"
done
s=$(req GET /console "$@"); loc=$(hval location)
case "$s:$loc" in 302:/*) ok "GET /console 302 relative Location $loc" ;; *) no "GET /console: status=$s location='$loc' (must be relative, no host or port)" ;; esac

c=QA4-CANARY-$$-$(date +%s)
for row in "GET /api/v1/auth/me?token=$c" "GET /api/v1/settings/public?access_token=$c" \
           "GET /v1/models?key=$c" "POST /v1/messages?api_key=$c" "GET /v1beta/models?Key=$c" "GET /v1/models?KEY=$c" \
           "GET /v1/models?k%65y=$c" "GET /v1/models?key%5B%5D=$c" "GET /v1/models?a=1&key[]=$c" \
           "POST /api/v1/auth/logout?x=1&refresh_token=$c" "POST /api/v1/auth/login?password=$c"; do
  m=${row%% *}; p=${row#* }
  s=$(req "$m" "$p" -g "$@")
  body=$(cat "$tmp/b")
  [ "$s" = 400 ] && [ "$body" = '{"error":"credentials_in_query"}' ] && ok "$m ${p%%\?*}?$(printf '%s' "${p#*\?}" | sed "s/$c/<canary>/") 400, fixed body" \
    || no "$m $(printf '%s' "$p" | sed "s/$c/<canary>/"): status=$s body='$(printf '%s' "$body" | head -c 80)' (want 400 and the fixed body)"
done
# A declared oversized body must not turn into a 413 (which logs the request line) first.
s=$(req POST "/v1/messages?key=$c" -H 'Content-Length: 209715200' -H 'Content-Type: application/json' --data-binary x --max-time 10 "$@")
[ "$s" = 400 ] && ok "POST /v1/messages?key=<canary> with a declared 200 MB body: 400, not 413" || no "POST /v1/messages?key=<canary> 200 MB: status=$s (want 400 before the 413 check)"
s=$(req POST "/api/v1/auth/logout?token=$c" -H 'Content-Length: 209715200' -H 'Content-Type: application/json' --data-binary x --max-time 10 "$@")
[ "$s" = 400 ] && ok "POST /api/v1/auth/logout?token=<canary> with a declared 200 MB body: 400, not 413" || no "POST /api/v1/auth/logout?token=<canary> 200 MB: status=$s"
s=$(req GET "/api/v1/settings/email-unsubscribe?token=x" "$@")
[ "$s" != 400 ] || ! grep -q credentials_in_query "$tmp/b" && ok "GET /api/v1/settings/email-unsubscribe?token= not refused ($s): exact exemption" || no "email-unsubscribe refused"
s=$(req GET "/.fg-credentials-in-query" "$@")
[ "$s" = 404 ] && ok "GET /.fg-credentials-in-query 404 (internal only)" || no "GET /.fg-credentials-in-query: status=$s (must be internal)"
s=$(req GET "/v1/models?monkey=1" "$@")
[ "$s" != 400 ] && ok "GET /v1/models?monkey=1 not refused ($s): the name is anchored" || no "GET /v1/models?monkey=1 refused with 400"
s=$(req GET "/reset-password?token=$c" "$@"); ok "GET /reset-password?token=<canary> answered $s (SPA page)"
s=$(req GET "/api/v1/auth/oauth/google/callback?code=$c&state=$c" "$@"); ok "GET /api/v1/auth/oauth/google/callback?code=<canary>&state=<canary> answered $s"
for p in "/api/v1/auth/oauth/google/callback?code=$c&state=$c" "/reset-password?token=$c"; do
  s=$(req POST "$p" -H 'Content-Length: 209715200' -H 'Content-Type: application/json' --data-binary x --max-time 10 "$@")
  [ "$s" = 413 ] && ok "POST ${p%%\?*}?<canary> with a declared 200 MB body: 413" || no "POST ${p%%\?*} 200 MB: status=$s (want 413)"
done
if [ -n "${FORCE_502_PATH:-}" ]; then
  s=$(req GET "$FORCE_502_PATH?code=$c&state=$c" "$@")
  [ "$s" = 502 ] && ok "GET $FORCE_502_PATH?code=<canary>&state=<canary> 502 (upstream failed)" || no "GET $FORCE_502_PATH: status=$s (want 502)"
else echo "skip forced 502 (FORCE_502_PATH not set)"; fi
if [ -n "${NGINX_LOGS_CMD:-}" ]; then
  sleep 1
  n=$(sh -c "$NGINX_LOGS_CMD" 2>&1 | grep -c "$c" || true)
  [ "$n" = 0 ] && ok "canary appears 0 times in access.log and error.log (all cases above)" || { no "canary appears $n times in the nginx logs:"; sh -c "$NGINX_LOGS_CMD" 2>&1 | grep "$c" | sed "s/$c/<canary>/g" | cut -c1-200 | sed 's/^/     /'; }
else
  echo "skip log check (NGINX_LOGS_CMD not set)"
fi
if [ -n "${FIFO_PATH:-}" ] && [ -n "${NGINX_LOGS_CMD:-}" ]; then
  r=QA4-RESIDUAL-$$-$(date +%s)
  s=$(req GET "$FIFO_PATH?token=$r" --max-time 10 "$@"); sleep 1
  n=$(sh -c "$NGINX_LOGS_CMD" 2>&1 | grep "$r" | grep -c "is not a regular file" || true)
  echo "info residual: request-scoped crit message (GET $FIFO_PATH, status $s): its canary appears $n time(s) in error.log with the request line (PLAN section 17)"
fi

if [ "${LOGIN_LIMIT_TEST:-0}" = 1 ]; then   # only where nobody else logs in from this address
  # session route on the general API limit (QA cf1f2ce): 30 quick GETs of /api/v1/auth/me, no 429
  codes=""; for i in $(seq 1 30); do codes="$codes $(req GET /api/v1/auth/me "$@")"; done
  case "$codes" in *429*) no "GET /api/v1/auth/me x30: 429 in$codes (must be on fg_api, not the auth limit)" ;; *) ok "GET /api/v1/auth/me x30 in a burst: no 429 (fg_api)" ;; esac
  codes=""; for i in 1 2 3 4 5 6 7 8; do codes="$codes $(req POST /api/v1/auth/login -H 'Content-Type: application/json' --data-binary '{}' "$@")"; done
  case "$codes" in *429*) ok "POST /api/v1/auth/login x8 in a burst:$codes (429 after the burst)" ;; *) no "login rate limit: no 429 in$codes" ;; esac
  codes=""; for i in $(seq 1 12); do codes="$codes $(req POST /api/v1/auth/register -H 'Content-Type: application/json' --data-binary '{}' "$@")"; done
  case "$codes" in *429*) ok "POST /api/v1/auth/register x12 in a burst: 429 (strict auth limit kept)" ;; *) no "register: no 429 in$codes (must stay on fg_auth)" ;; esac
fi
s=$(req GET /login "$@")
csp2=$(grep -i "^content-security-policy: script-src 'self' 'unsafe-inline'; " "$tmp/h" | head -1)
if [ "$s" = 200 ] && [ -n "$csp2" ] && ! printf '%s' "$csp2" | grep -qi airwallex && grep -qi "^content-security-policy:.*nonce-" "$tmp/h"; then
  ok "GET /login: nginx's second CSP present, no airwallex host in it; sub2api's nonce CSP kept"
else no "GET /login: status $s, second CSP '$(printf '%s' "$csp2" | cut -c1-80)' (must exist without airwallex, next to the nonce CSP)"; fi
[ "$fail" = 0 ] && echo "compat-check OK" || { echo "compat-check FAILED" >&2; exit 1; }
