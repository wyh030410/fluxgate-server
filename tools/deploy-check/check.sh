#!/bin/sh
# Validates deploy/ without touching a server:
#   1. `docker compose config -q` for both Compose projects, with dummy secrets
#   2. `nginx -t` on deploy/nginx/* inside the official nginx image, with a
#      throwaway self-signed certificate at the Let's Encrypt paths.
# Needs Docker. Run from anywhere: sh tools/deploy-check/check.sh
set -eu

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
NGINX_IMAGE=${NGINX_IMAGE:-nginx:1.27-alpine}
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

echo "== compose: deploy/new-api"
(cd "$ROOT/deploy/new-api" && \
  PG_PASSWORD=x REDIS_PASSWORD=x SESSION_SECRET=x \
  docker compose --env-file /dev/null -f docker-compose.yml config -q)

echo "== compose: deploy/sub2api/s-old (S-old layout, kept as the rollback reference)"
(cd "$ROOT/deploy/sub2api/s-old" && \
  POSTGRES_PASSWORD=x \
  docker compose --env-file /dev/null -f docker-compose.yml -f docker-compose.override.yml config -q)

echo "== compose: deploy/sub2api/s-old fails without POSTGRES_PASSWORD"
if (cd "$ROOT/deploy/sub2api/s-old" && env -u POSTGRES_PASSWORD \
  docker compose --env-file /dev/null -f docker-compose.yml -f docker-compose.override.yml config -q) 2>/dev/null; then
  echo "expected a missing POSTGRES_PASSWORD to fail" >&2
  exit 1
fi

echo "== compose: deploy/sub2api (fresh stack, PLAN.md)"
NS="$ROOT/deploy/sub2api"
nsimg=$(sed -n 's/^SUB2API_IMAGE=//p' "$NS/.env.example" | tr -d '\r')
nsdummy="SUB2API_IMAGE=$nsimg PG_SUPERUSER_PASSWORD=x APP_DB_PASSWORD=x REDIS_PASSWORD=x JWT_SECRET=x TOTP_ENCRYPTION_KEY=x ADMIN_EMAIL=a@example.test ADMIN_PASSWORD=x UPSTREAM_HOSTS=api.anthropic.com"
nsr=$(env $nsdummy docker compose --env-file /dev/null --project-directory "$NS" -f "$NS/compose.yml" config 2>&1) || { echo "fresh compose does not render: $nsr" >&2; exit 1; }
for v in SUB2API_IMAGE PG_SUPERUSER_PASSWORD APP_DB_PASSWORD REDIS_PASSWORD JWT_SECRET TOTP_ENCRYPTION_KEY ADMIN_PASSWORD; do
  if (env $nsdummy env -u "$v" docker compose --env-file /dev/null --project-directory "$NS" -f "$NS/compose.yml" config -q) >/dev/null 2>&1; then
    echo "fresh compose renders without $v" >&2; exit 1
  fi
done
[ "$(printf '%s\n' "$nsr" | grep -c '^ *image: ')" = 3 ] || { echo "fresh compose: expected 3 images" >&2; exit 1; }
printf '%s\n' "$nsr" | grep '^ *image: ' | grep -vqE '@sha256:[0-9a-f]{64}$' && { echo "fresh compose: an image is not pinned by digest (floor 10)" >&2; exit 1; }
[ "$(printf '%s\n' "$nsr" | grep -c 'published:')" = 1 ] && printf '%s\n' "$nsr" | grep -q 'host_ip: 127.0.0.1' && printf '%s\n' "$nsr" | grep -q 'published: "18090"' \
  || { echo "fresh compose: exactly one published port, 127.0.0.1:18090 (floor 1, 6)" >&2; exit 1; }
printf '%s\n' "$nsr" | grep -q 'SECURITY_URL_ALLOWLIST_ENABLED: "true"' || { echo "fresh compose: URL allowlist not on" >&2; exit 1; }
# The app runs on Shanghai time (container TZ, read by sub2api as its timezone; desktop PR #37).
tzapp=$(printf '%s\n' "$nsr" | awk '/^services:/{s=1; next} s && /^  [a-z]/{svc=$1} s && svc=="sub2api:" && /^ +TZ: /{print $2}')
[ "$tzapp" = Asia/Shanghai ] || { echo "fresh compose: sub2api TZ must be Asia/Shanghai (got '${tzapp:-none}')" >&2; exit 1; }
# App settings the plan fixes (PLAN section 12): 15-minute access tokens, 7-day refresh tokens,
# a fixed TOTP key from .env, and the balance reserve at the upstream default (variable absent).
appenv() { printf '%s\n' "$nsr" | awk -v k="$1" '/^services:/{s=1; next} s && /^  [a-z]/{svc=$1} s && svc=="sub2api:" && $1==k":"{sub(/^ +[A-Z_]+: /,""); gsub(/"/,""); print}'; }
[ "$(appenv JWT_ACCESS_TOKEN_EXPIRE_MINUTES)" = 15 ] || { echo "fresh compose: JWT_ACCESS_TOKEN_EXPIRE_MINUTES must be 15" >&2; exit 1; }
[ "$(appenv JWT_REFRESH_TOKEN_EXPIRE_DAYS)" = 7 ] || { echo "fresh compose: JWT_REFRESH_TOKEN_EXPIRE_DAYS must be 7" >&2; exit 1; }
[ "$(appenv TOTP_ENCRYPTION_KEY)" = x ] || { echo "fresh compose: TOTP_ENCRYPTION_KEY must come from .env" >&2; exit 1; }
case "$(appenv CONCURRENCY_PING_INTERVAL)" in ""|10) ;; *) echo "fresh compose: CONCURRENCY_PING_INTERVAL must be absent or 10 (G4 decision, PLAN section 17)" >&2; exit 1 ;; esac
! grep -Eq '^CONCURRENCY_PING_INTERVAL=' "$ROOT/deploy/sub2api/.env.example" || { echo ".env.example: CONCURRENCY_PING_INTERVAL must not be set (G4 decision)" >&2; exit 1; }
[ -z "$(appenv BILLING_MINIMUM_BALANCE_RESERVE)" ] || { echo "fresh compose: BILLING_MINIMUM_BALANCE_RESERVE must not be set (upstream default)" >&2; exit 1; }
# PostgreSQL and Redis are reachable only on the compose network: no published port (credential control 1).
for svc in postgres redis; do
  printf '%s\n' "$nsr" | awk -v w="  $svc:" '/^services:/{s=1; next} s && /^  [a-z]/{f=($0==w)} s && f' | grep -qE '^ +(ports|published):' \
    && { echo "fresh compose: $svc must not publish a port" >&2; exit 1; }
done
[ "$(printf '%s\n' "$nsr" | awk '/^[a-z]/{f=($0=="services:")} f' | grep -c 'max-size: 20m')" = 3 ] || { echo "fresh compose: every service needs capped logs" >&2; exit 1; }

echo "== nginx -t ($NGINX_IMAGE)"
le="$WORK/letsencrypt"
mkdir -p "$le/live/fluxgate.tech"
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=fluxgate.tech" \
  -keyout "$le/live/fluxgate.tech/privkey.pem" -out "$le/live/fluxgate.tech/fullchain.pem" 2>/dev/null
openssl dhparam -dsaparam -out "$le/ssl-dhparams.pem" 2048 2>/dev/null
# Minimal stand-in for certbot's options-ssl-nginx.conf.
printf 'ssl_session_cache shared:le_nginx_SSL:10m;\nssl_protocols TLSv1.2 TLSv1.3;\n' > "$le/options-ssl-nginx.conf"

docker run --rm \
  -v "$ROOT/deploy/nginx/fluxgate:/etc/nginx/conf.d/fluxgate.conf:ro" \
  -v "$ROOT/deploy/nginx/fluxgate-public.conf:/etc/nginx/snippets/fluxgate-public.conf:ro" \
  -v "$le:/etc/letsencrypt:ro" \
  "$NGINX_IMAGE" nginx -t

echo "== cutover configs: static assertions (deploy/sub2api-cutover)"
CUT="$ROOT/deploy/sub2api-cutover"
fail=0
bad() { echo "FAIL: $*" >&2; fail=1; }
# E1/E2: nothing proxies to new-api (127.0.0.1:3000) after the cutover.
for f in "$CUT"/nginx/fluxgate-*.conf "$CUT"/nginx/pool.hardened.conf "$CUT"/nginx/pool.maintenance.conf; do
  grep -Eq '^[^#]*proxy_pass[^;]*:3000' "$f" && bad "$f proxies to port 3000"
  grep -Eq '^[^#]*@newapi' "$f" && bad "$f references @newapi"
done
# E5: the access-log format carries no query string or referer.
fmt=$(sed -n '/^log_format fg_noquery/,/;/p' "$CUT/nginx/fluxgate-limits.conf")
test -n "$fmt" || bad "log_format fg_noquery missing"
echo "$fmt" | grep -Eq '\$(request|args|query_string|request_uri|http_referer)([^a-z_]|$)|\$arg_' && bad "fg_noquery logs a query string"
# Every server that logs uses fg_noquery.
for f in "$CUT/nginx/fluxgate-sub2api.conf" "$CUT/nginx/fluxgate-maintenance.conf" "$CUT/nginx/pool.hardened.conf" "$CUT/nginx/pool.maintenance.conf" "$CUT/nginx/fluxgate-admin-tunnel.conf"; do
  grep -Eq '^[[:space:]]*access_log[^;]*fg_noquery' "$f" || bad "$f: access_log without fg_noquery"
  grep -E '^[[:space:]]*access_log' "$f" | grep -vqE 'fg_noquery|off;' && bad "$f: an access_log not using fg_noquery"
  # security S2: every server block, port 80 included, has its own fg_noquery access_log
  # (without one, nginx logs ?key= in the default format). pool.live.conf is the verbatim
  # pre-cutover copy kept for rollback and is not installed after the cutover.
  awk -v F="$f" '
    /^[[:space:]]*#/ { next }
    /^server[[:space:]]*\{/ { ins=1; d=0; start=NR; hl=0 }
    ins { o=gsub(/\{/, "{"); c=gsub(/\}/, "}"); d+=o-c
          if ($0 ~ /^[[:space:]]*access_log[^;]*fg_noquery/) hl=1
          if (d==0) { if (!hl) { printf "%s:%d: server block without access_log ... fg_noquery\n", F, start; bad=1 } ins=0 } }
    END { exit bad }' "$f" >&2 || bad "$f: a server block logs without fg_noquery (S2)"
done
# Exactly one nosniff on proxied responses: a location that adds its own nosniff in front of
# sub2api (which sends one too) must hide the upstream header (web test 2026-12-22).
for f in "$CUT/nginx/fluxgate-sub2api.conf" "$ROOT/deploy/sub2api/qa/front-server.inc"; do
  awk -v F="$f" '
    /^[[:space:]]*#/ { next }
    /location[^{]*\{/ { inl=1; d=0; add=0; hide=0; prox=0; start=NR }
    inl { o=gsub(/\{/, "{"); c=gsub(/\}/, "}"); d+=o-c
          if ($0 ~ /add_header X-Content-Type-Options/) add=1
          if ($0 ~ /proxy_hide_header X-Content-Type-Options/) hide=1
          if ($0 ~ /proxy_pass|fluxgate-sub2api-proxy/) prox=1
          if (d<=0) { if (add && prox && !hide) { printf "%s:%d: proxied location adds nosniff without proxy_hide_header\n", F, start; bad=1 } inl=0 } }
    END { exit bad }' "$f" >&2 || bad "$f: duplicate nosniff on a proxied location"
done
# security S1: the admin hostname is closed to the internet (a server-level "return 403;" in the 443
# server, which runs before every location, or the owner allow-list snippet), or open as the owner
# decided on 2026-12-28: signing in with password and phone code only, so no admin API key, no Google
# sign-in and no registration there.
if ! awk '/^[[:space:]]*#/ {next} /listen 443/ {s=1} s && /^    (return 403;|include snippets\/fluxgate-admin-allow\.conf;)/ {ok=1} END {exit !ok}' "$CUT/nginx/pool.hardened.conf"; then
  awk '$0 == "    location ^~ /api/v1/admin/ {" {p=1; next} p && /^    }/ {exit} p && $0 == "        if ($http_x_api_key) { return 403; }" {ok=1} END {exit !ok}' "$CUT/nginx/pool.hardened.conf" \
    || bad "pool.hardened: open admin hostname must refuse admin API keys (S1)"
  grep -Fq 'location ^~ /api/v1/auth/oauth/ { return 302 /login; }' "$CUT/nginx/pool.hardened.conf" || bad "pool.hardened: open admin hostname must not start a Google sign-in (S1)"
  grep -Fq 'location = /api/v1/auth/register { default_type application/json; return 404' "$CUT/nginx/pool.hardened.conf" || bad "pool.hardened: open admin hostname must not register accounts (S1)"
fi
grep -Eq '^[^#]*allow all' "$CUT/nginx/pool.hardened.conf" && bad "pool.hardened: allow all on the admin hostname (S1)"
# Rate limits on login and admin on both hosts.
for f in "$CUT/nginx/fluxgate-sub2api.conf" "$CUT/nginx/pool.hardened.conf"; do
  grep -Eq 'limit_req zone=fg_auth' "$f" || bad "$f: no limit_req on auth"
  # route-to-zone mapping (QA cf1f2ce, PLAN section 12): the console's session routes take fg_api,
  # the rest of /api/v1/auth/ keeps fg_auth, and the password login also has fg_login
  zones() { awk -v L="$2" '$0 == "    location " L " {" {p=1; next} p && /^    }/ {exit} p && /limit_req zone=/ {sub(/.*zone=/, ""); sub(/ .*/, ""); printf "%s ", $0}' "$1"; }
  for r in me refresh logout revoke-all-sessions oauth/bind-token; do
    [ "$(zones "$f" "= /api/v1/auth/$r")" = "fg_api " ] || bad "$f: /api/v1/auth/$r must have exactly the fg_api limit"
  done
  [ "$(zones "$f" "^~ /api/v1/auth/")" = "fg_auth " ] || bad "$f: /api/v1/auth/ must keep the fg_auth limit"
  [ "$(zones "$f" "= /api/v1/auth/login")" = "fg_auth fg_login " ] || bad "$f: /api/v1/auth/login must have fg_auth and fg_login"
  case "$f" in
    */fluxgate-sub2api.conf) grep -Eq '^[[:space:]]*location \^~ /api/v1/admin/ \{ default_type application/json; return 404' "$f" || bad "$f: admin API must be closed on the public host (floor item 3)" ;;
    *) grep -Eq 'limit_req zone=fg_admin' "$f" || bad "$f: no limit_req on admin" ;;
  esac
done
# Retired new-api surface: /api/ catch-all is 404 JSON, payment callbacks 503.
grep -Eq 'location \^~ /api/ ' "$CUT/nginx/fluxgate-retired.conf" || bad "retired: no /api/ catch-all"
for cb in /api/user/epay/notify /api/subscription/epay/notify /api/stripe/webhook /api/creem/webhook /api/waffo/webhook /api/waffo-pancake/webhook/; do
  grep -Fq "$cb" "$CUT/nginx/fluxgate-retired.conf" || bad "retired: payment callback $cb not pinned"
done
# Drill compose: every interpolated secret is required (${X:?}).
grep -Eo '\$\{[A-Z_]*(PASSWORD|SECRET|KEY)[^}]*\}' "$CUT/drill/compose.yml" | grep -v ':?' && bad "drill compose: optional secret"
grep -q 'SECURITY_URL_ALLOWLIST_ENABLED=true' "$CUT/drill/compose.yml" || bad "drill compose: URL allowlist off"
# The URL expectation table is well-formed (6 tab-separated columns).
awk -F'\t' '!/^#/ && NF && NF!=6 {print FILENAME": line "NR; e=1} END{exit e}' "$ROOT/tools/deploy-check/cutover-urls.tsv" || bad "cutover-urls.tsv malformed"
# Every file of the cutover kit is UTF-8 (a GBK byte once slipped into two files).
kit=$(cd "$ROOT" && git ls-files deploy/sub2api-cutover tools/deploy-check 2>/dev/null) || kit=$(cd "$ROOT" && find deploy/sub2api-cutover tools/deploy-check -type f)
command -v iconv >/dev/null || bad "iconv missing (needed for the UTF-8 check)"
for f in $kit; do
  case "$f" in *.png|*.ico) continue ;; esac
  iconv -f UTF-8 -t UTF-8 "$ROOT/$f" 2>/dev/null | cmp -s - "$ROOT/$f" || bad "$f is not valid UTF-8"
done
# M1: the sub2api model API is only /v1 and /v1beta. Every other path the
# backend registers on the root engine must be closed on fluxgate.tech (by
# fluxgate-sub2api-rootapi.conf or the /api/ catch-all) and on the admin host
# (path allow-list ending in a 404 catch-all). Routes are read from the source.
RT="$ROOT/src/sub2api/backend/internal/server/routes"
grep -q 'include snippets/fluxgate-sub2api-rootapi.conf;' "$CUT/nginx/fluxgate-sub2api.conf" || bad "fluxgate.sub2api: root model API snippet not included"
rx=$(sed -n 's/^location ~ \(.*\) {$/\1/p' "$CUT/nginx/fluxgate-sub2api-rootapi.conf" | head -1)
test -n "$rx" || bad "rootapi: regex location not found"
grep -Eq '^location \^~ /\.well-known/oauth- \{' "$CUT/nginx/fluxgate-sub2api-rootapi.conf" || bad "rootapi: /.well-known/oauth- not closed"
roots=$( { grep -ho 'rootRoute(http\.Method[A-Za-z]*, "/[^"]*"' "$RT/gateway.go" | sed 's/.*"\(\/[^"]*\)"/\1/'
           grep -ho 'prefix+"/[^"]*"' "$RT/gateway.go" | sed 's/prefix+"\(\/[^"]*\)"/\1/' | sed 'h; s#^#/v3#; p; g; s#^#/api/v3#'
           grep -hoE '\br\.(GET|POST|PUT|PATCH|DELETE|Any|Group)\("/[^"]*"' "$RT/gateway.go" "$RT/mcp.go" | sed 's/.*("\(\/[^"]*\)"/\1/'
         } | sort -u | grep -vE '^/(v1|v1beta)(/|$)' || true)
test "$(printf '%s\n' "$roots" | grep -c .)" -gt 20 || bad "could not read sub2api root routes from $RT"
for p in $roots; do
  case "$p" in /api/*|/.well-known/oauth-*) continue ;; esac
  printf '%s\n' "$p" | grep -Eq "$rx" || bad "root route $p is not closed by fluxgate-sub2api-rootapi.conf"
done
PH="$CUT/nginx/pool.hardened.conf"
grep -Eq '^[[:space:]]*location / \{ default_type application/json; return 404' "$PH" || bad "pool.hardened: catch-all location / must return 404 (allow-list, M1)"
grep -E 'location / \{' "$PH" | grep -q 'fluxgate-sub2api-proxy' && bad "pool.hardened: location / proxies to T"
grep -A1 'location \^~ /api/v1/ {' "$PH" | grep -q 'limit_req zone=fg_api' || bad "pool.hardened: /api/v1/ without limit_req fg_api"
grep -E '^[^#]*location[^{]*/v1(beta)?/' "$PH" | grep -q 'proxy' && bad "pool.hardened: model API proxied"
grep -q 'rewrite \^ /? break;' "$PH" || bad "pool.hardened: SPA routes must reach T as / only"
spa=$(sed -n 's/^[[:space:]]*location ~ ^\/(\([a-z|-]*\))(\/|\$) {$/\1/p' "$PH")
test -n "$spa" || bad "pool.hardened: SPA route allow-list not found"
for seg in $(grep -hoE "path: '/[a-z][a-z0-9-]*" "$ROOT"/src/sub2api/frontend/src/router/*.ts | sed "s#path: '/##" | sort -u); do
  [ "$seg" = setup ] && continue
  printf '%s\n' "$spa" | tr '|' '\n' | grep -qx "$seg" || bad "pool.hardened: SPA route /$seg is not allow-listed (recheck ROUTES.md §5)"
  printf '/%s\n' "$seg" | grep -Eq "$rx" && bad "SPA route /$seg collides with the closed root model API"
done
# L6: sub2api sends the nonce CSP itself; nginx adds none on the sub2api sites,
# and the URL table asserts the header on both hosts.
# Exception: the static old-client page /oauth/desktop/authorize is not sub2api and carries its own CSP.
awk '/^server /{loc=""} /^ *location /{loc=$0} /^[^#]*add_header[[:space:]]+Content-Security-Policy/{ if (!(FILENAME ~ /pool\.hardened\.conf$/ && loc == "") && loc !~ /location = \/oauth\/desktop\/authorize / && !(FILENAME ~ /fluxgate-sub2api\.conf$/ && loc ~ /^    location \/ \{/)) { print FILENAME": "loc; bad=1 } } END{exit bad}' "$CUT/nginx/fluxgate-sub2api.conf" "$PH" >/dev/null || bad "nginx adds a CSP on a sub2api site outside the console's location / (second CSP)"
# Second console CSP (security item 4): exactly this line, whole-line compare, in fluxgate-sub2api.conf
# location / and in the QA front's location /. The admin hostname, open since 2026-12-28, has it for the whole
# server, with its own origin in connect-src and the public host in img-src (absolute logo URL).
csp2_line='add_header Content-Security-Policy "script-src '\''self'\'' '\''unsafe-inline'\''; style-src '\''self'\'' '\''unsafe-inline'\'' https://fonts.googleapis.com; frame-src '\''self'\''; connect-src '\''self'\'' wss://fluxgate.tech; img-src '\''self'\'' data: blob:; font-src '\''self'\'' data: https://fonts.gstatic.com; object-src '\''none'\''; base-uri '\''self'\''; form-action '\''self'\''; frame-ancestors '\''none'\''" always;'
[ "$(grep -cxF "        $csp2_line" "$CUT/nginx/fluxgate-sub2api.conf")" = 1 ] || bad "fluxgate-sub2api.conf: second console CSP missing or changed"
[ "$(grep -cxF "    $csp2_line" "$ROOT/deploy/sub2api/qa/front-server.inc")" = 1 ] || bad "QA front: second console CSP differs from fluxgate-sub2api.conf"
# Admin tunnel listener (security review of 29dff0a, item 1): loopback 127.0.0.1:18092 only, the same
# second CSP with connect-src for that origin and the public host in img-src (absolute logo URL). The runtime test below checks both CSPs through it.
csp2_tunnel=$(printf '%s' "$csp2_line" | sed "s|connect-src 'self' wss://fluxgate.tech; img-src 'self' data: blob:;|connect-src 'self' ws://127.0.0.1:18092; img-src 'self' data: blob: https://fluxgate.tech;|")
[ "$csp2_tunnel" != "$csp2_line" ] || bad "deploy-check: cannot derive the tunnel CSP"
[ "$(grep -cxF "    $(printf '%s' "$csp2_tunnel" | sed 's|ws://127.0.0.1:18092|wss://sub2api.fluxgate.tech|')" "$PH")" = 1 ] || bad "pool.hardened: second console CSP missing or changed"
# Its own site file (security review of 4600c35), enabled at RUNBOOK section 1, so it is up from
# PLAN section 18 step 1, before the public site switches; the runtime tests below start it next to a
# stand-in for the live site (before the switch) and next to fluxgate-sub2api.conf (after).
AT="$CUT/nginx/fluxgate-admin-tunnel.conf"
[ "$(grep -cxF "        $csp2_tunnel" "$AT")" = 1 ] || bad "fluxgate-admin-tunnel.conf: admin tunnel CSP missing or changed"
[ "$(grep -E '^[^#]*listen' "$AT")" = "    listen 127.0.0.1:18092;" ] || bad "fluxgate-admin-tunnel.conf: must listen on exactly 127.0.0.1:18092 and nothing else"
for f in "$CUT"/nginx/*; do [ "$f" = "$AT" ] || ! grep -Eq '^[^#]*listen[^;]*18092' "$f" || bad "$f: only fluxgate-admin-tunnel.conf may listen on 18092"; done
grep -q '^    include snippets/fluxgate-no-cred-query.conf;' "$AT" || bad "fluxgate-admin-tunnel.conf: server-level include of fluxgate-no-cred-query.conf missing"
grep -Eq '^[^#]*connection_upgrade' "$AT" && bad "fluxgate-admin-tunnel.conf: must not use connection_upgrade (only the public site files define it)"
# the written-out proxy settings equal the shared proxy snippet (with the tunnel's own upgrade map)
sed '/^#/d; /^$/d; s/\$connection_upgrade/$fg_tunnel_connection/; s/^/        /' "$CUT/nginx/fluxgate-sub2api-proxy.conf" > "$WORK/tunnel-proxy.want"
awk '/^        proxy_/' "$AT" | grep -v proxy_hide_header > "$WORK/tunnel-proxy.got"
cmp -s "$WORK/tunnel-proxy.want" "$WORK/tunnel-proxy.got" || bad "fluxgate-admin-tunnel.conf: proxy settings differ from fluxgate-sub2api-proxy.conf"
# only section 1 (first install, PLAN section 18 step 0) counts: the enable command must be there
rb1=$(awk '/^## 1\./{p=1; next} /^## 2\./{p=0} p' "$ROOT/deploy/sub2api/RUNBOOK.md")
printf '%s\n' "$rb1" | grep -q '^sudo ln -s /etc/nginx/sites-available/fluxgate-admin-tunnel /etc/nginx/sites-enabled/fluxgate-admin-tunnel$' || bad "RUNBOOK section 1 must enable fluxgate-admin-tunnel.conf"
printf '%s\n' "$rb1" | grep -q '^sudo install -m 0644 nginx/fluxgate-limits.conf /etc/nginx/conf.d/fluxgate-limits.conf$' || bad "RUNBOOK section 1 must install fluxgate-limits.conf (the tunnel needs it)"
printf '%s\n' "$rb1" | grep -q '^sudo rm -f /etc/nginx/sites-enabled/fluxgate-admin-tunnel /etc/nginx/conf.d/fluxgate-limits.conf && sudo nginx -t && sudo systemctl reload nginx$' || bad "RUNBOOK section 1 must give the step 0 rollback command"
# multiplier B1 and G2: the multiplier is PENDING_OWNER or a positive number, check-models
# reads it and fails while it is pending; the cooldown is asserted from the settings row only.
OD="$ROOT/deploy/sub2api/ops/owner-decisions.env"
CM="$ROOT/deploy/sub2api/ops/check-models.sh"
[ "$(grep -c '^GROUP_RATE_MULTIPLIER=' "$OD")" = 1 ] || bad "owner-decisions.env: exactly one GROUP_RATE_MULTIPLIER line"
grep -Eqx 'GROUP_RATE_MULTIPLIER=(PENDING_OWNER|[0-9]+(\.[0-9]+)?)' "$OD" || bad "owner-decisions.env: GROUP_RATE_MULTIPLIER must be PENDING_OWNER or a number"
grep -Eqx 'GROUP_RATE_MULTIPLIER=0+(\.0+)?' "$OD" && bad "owner-decisions.env: GROUP_RATE_MULTIPLIER must not be 0"
grep -q 'owner-decisions.env' "$CM" && grep -q 'owner decision pending' "$CM" || bad "check-models.sh must read owner-decisions.env and fail while the multiplier is pending"
grep -q "jq -e '.enabled == true and .cooldown_minutes == 1'" "$CM" || bad "check-models.sh must assert the overload cooldown is enabled, 1 minute"
grep -Eiq '(insert|update)[^|]*settings' "$CM" && bad "check-models.sh must not write settings"
# SVG headers (coco and security 2026-12-24): /brand/ and /logo.svg carry the sandbox CSP and nosniff
for loc in 'location /brand/ {' 'location = /logo.svg {'; do
  grep -A8 -F "$loc" "$ROOT/deploy/sub2api-cutover/nginx/fluxgate-static.conf" | grep -qF "add_header Content-Security-Policy \"default-src 'none'; style-src 'unsafe-inline'; img-src 'self' data:; sandbox\" always;" &&
  grep -A8 -F "$loc" "$ROOT/deploy/sub2api-cutover/nginx/fluxgate-static.conf" | grep -qF 'add_header X-Content-Type-Options "nosniff" always;' || bad "fluxgate-static.conf: $loc needs the sandbox CSP and nosniff"
done
grep -q '倍率 1，' "$ROOT/deploy/sub2api/PLAN.md" && bad "PLAN: the production multiplier is owner-decisions.env (0.3), not 1"
# launch models (owner 2026-12-23, coco item 168; Sonnet 4.5 off and Fable 5.2 on since 2026-12-24): 11 distinct models (a switch-day drop changes
# this count in the follow-up commit, RUNBOOK section 7), a group card for each new model on the list,
# 22 calls in switch-day 9.1 and coco's rule that a failing new model is left off without blocking
PM="$ROOT/deploy/sub2api/ops/priced-models.txt"
pm=$(grep -v '^#' "$PM" | grep .)
[ "$(printf '%s\n' "$pm" | wc -l)" = 11 ] && [ "$(printf '%s\n' "$pm" | sort -u | wc -l)" = 11 ] || bad "priced-models.txt: exactly 11 distinct models"
printf '%s\n' "$pm" | grep -q sonnet-4-5 && bad "priced-models.txt: Sonnet 4.5 was retired by Anthropic on 2026-11-30"
for m in $(printf '%s\n' "$pm" | grep -Ex 'claude-(opus|sonnet)-5-6'); do
  grep -qF "models: [\"$m\"]" "$ROOT/deploy/sub2api/ops/admin-config.sh" || bad "admin-config.sh: no group price card for $m"
done
RBF="$ROOT/deploy/sub2api/RUNBOOK.md"
grep -q '11 个模型各用真的 Claude Code 发 1 次.*共 11 次' "$RBF" && grep -q '| ① 11 次都有正常回复' "$RBF" || bad "RUNBOOK section 7: the real-upstream row must make 11 calls with Claude Code (one per model)"
grep -q 'Opus 5.6 或 Sonnet 5.6 失败\*\*（coco 决定，2026-12-23）：这个模型留在白名单外，其余模型照常上线，不阻塞切换' "$RBF" || bad "RUNBOOK section 7: coco's rule for a failing Opus 5.6 or Sonnet 5.6 is missing"
grep -q '只做这 11 次' "$ROOT/deploy/sub2api/PLAN.md" || bad "PLAN section 11: the blocking check is 11 calls with Claude Code"
# Claude Code only (owner 2026-12-24): group switch, forged-client rules, and nothing that would lift them unnoticed
grep -q 'claude_code_only: true' "$ROOT/deploy/sub2api/ops/admin-config.sh" || bad "admin-config.sh: the sold group must be Claude Code only"
grep -q 'claude_code_only' "$CM" || bad "check-models.sh must check claude_code_only"
grep -q '^map .* \$fg_forged_client {' "$CUT/nginx/fluxgate-limits.conf" || bad "fluxgate-limits.conf: the forged-client map is missing"
for l in /v1/messages /v1/messages/count_tokens; do
ccl=$(awk -v s="    location = $l {" '$0 == s {p=1} p {print} p && /^    }/ {exit}' "$CUT/nginx/fluxgate-sub2api.conf")
for want in 'limit_req zone=fg_api burst=40 nodelay;' 'if ($fg_forged_client) {' 'return 400 ' 'include snippets/fluxgate-sub2api-proxy.conf;'; do
  printf '%s' "$ccl" | grep -qF -- "$want" || bad "fluxgate-sub2api.conf: location = $l lacks: $want"
done
done
printf '%s\n' "$(awk '/^## 7\./{p=1; next} /^## 8\./{p=0} p' "$RBF")" | grep -q 'client-check.sh https://fluxgate.tech' || bad "RUNBOOK section 7: the Claude Code only check is missing"
grep -Eq '18 次|9 个模型的白名单|列出 9 个模型' "$ROOT/deploy/sub2api/PLAN.md" "$RBF" "$ROOT/deploy/sub2api/OWNER-GUIDE.md" && bad "PLAN, RUNBOOK or OWNER-GUIDE still names 9 models or 18 calls"
# price override (gateway 2026-12-23): gateway's file byte for byte, pinned in check-models.sh,
# mounted read only and named by PRICING_OVERRIDE_FILE; exactly the three flat-priced models
PF="$ROOT/deploy/sub2api/pricing/claude-flat-prices.json"
pfsha=$(sha256sum "$PF" | cut -d' ' -f1)
grep -qx "FLAT_SHA=$pfsha" "$CM" || bad "check-models.sh: FLAT_SHA must be the sha256 of pricing/claude-flat-prices.json ($pfsha)"
[ "$(jq -c 'keys' "$PF")" = '["claude-opus-5-6","claude-sonnet-5","claude-sonnet-5-6"]' ] || bad "pricing/claude-flat-prices.json: exactly claude-opus-5-6, claude-sonnet-5, claude-sonnet-5-6"
jq -e 'all(.[]; .long_context_input_cost_multiplier == 1 and .long_context_output_cost_multiplier == 1 and ([.input_cost_per_token, .output_cost_per_token, .cache_read_input_token_cost, .cache_creation_input_token_cost, .cache_creation_input_token_cost_above_1hr] | all(. > 0)))' "$PF" > /dev/null || bad "pricing/claude-flat-prices.json: flat long context and no zero or missing price"
[ "$(appenv PRICING_OVERRIDE_FILE)" = /etc/sub2api/pricing/claude-flat-prices.json ] || bad "fresh compose: PRICING_OVERRIDE_FILE must be /etc/sub2api/pricing/claude-flat-prices.json"
printf '%s\n' "$nsr" | grep -A4 'source: .*/deploy/sub2api/pricing$' | grep -q 'target: /etc/sub2api/pricing' && printf '%s\n' "$nsr" | grep -A4 'source: .*/deploy/sub2api/pricing$' | grep -q 'read_only: true' || bad "fresh compose: pricing/ must be mounted read only at /etc/sub2api/pricing"
RB7=$(awk '/^## 7\./{p=1; next} /^## 8\./{p=0} p' "$RBF")
# fast mode (gateway 2026-12-23): no card may sell Opus fast at the standard price; check-models
# asserts it on the database and admin-config.sh never sets the field
grep -q 'fast_multiplier' "$ROOT/deploy/sub2api/ops/admin-config.sh" && bad "admin-config.sh must not set fast_multiplier (empty is the official 2x)"
# switch-day fallback (security review of fd274b9): the override loop covers only listed models, so a model
# taken off priced-models.txt does not fail check-models; check-models-test.sh M2 proves it and runs in CI
grep -qF "jq -r 'keys[]' \"\$ovf\" | grep -Fx -f <(printf '%s\\n' \"\$want\")" "$CM" || bad "check-models.sh: the override loop must skip models not in priced-models.txt"
grep -q 'check-models-test.sh' "$ROOT/.github/workflows/repo-checks.yml" || bad "repo-checks must run ops/test/check-models-test.sh"
grep -q "fast_multiplier <> 2" "$CM" || bad "check-models.sh must fail on an Opus card whose fast_multiplier is not empty or 2"
# CNY rate (owner 2026-12-23, coco item 150): 7, the site constant is the single source
grep -q '人民币汇率 7.*`site/src/lib/price.ts` 的 `CNY_PER_USD = 7`' "$ROOT/deploy/sub2api/PLAN.md" || bad "PLAN section 19: the CNY rate decision (7, site/src/lib/price.ts) is missing"
grep -q 'Opus 5.6 的 fast mode 在我们使用的第一方 Claude API 上不提供，带 speed: "fast" 的请求会被上游拒绝' "$ROOT/deploy/sub2api/PLAN.md" || bad "PLAN section 11: the fast-mode limits are missing"
grep -q '经 /v1/chat/completions 且带 reasoning_effort 的请求，0.2.31 走通用 thinking 分支' "$ROOT/deploy/sub2api/PLAN.md" && grep -q '30 天数据保留要求或零数据保留资格' "$ROOT/deploy/sub2api/PLAN.md" || bad "PLAN section 11: the known limits for the new models are missing"
# step 1 split: the worker's admin-config.sh only uses the admin API with the owner's key file,
# never accepts the commitment, never manages keys, never writes the database
AC="$ROOT/deploy/sub2api/ops/admin-config.sh"
grep -Eiq 'admin-api-key|psql|docker' "$AC" && bad "admin-config.sh: must not manage admin keys or touch the database"
# no ops script may call the accept endpoint: outside admin-config.sh (whose only compliance call
# is the GET below) and its test, no file under ops/ may even contain the word, case-insensitive.
# That also catches a path built from variables or an encoded accept.
acc=$(cd "$ROOT/deploy/sub2api/ops" && grep -rliE 'compliance' . | grep -vxE '\./admin-config\.sh|\./test/admin-config-test\.sh' || true)
[ -z "$acc" ] || bad "ops: only admin-config.sh and its test may mention compliance (never the accept endpoint): $acc"
[ "$(grep -o 'api [A-Z]* /api/v1/admin/compliance[^ "]*' "$AC")" = "api GET /api/v1/admin/compliance" ] || bad "admin-config.sh: the only compliance call is the GET status check"
grep -Eq 'POST /api/v1/admin/accounts|DELETE ' "$AC" && bad "admin-config.sh: must not create or delete accounts or delete anything"
grep -q 'x-api-key: %s.*head -1 "\$KEYF"' "$AC" && grep -q -- '-K -' "$AC" || bad "admin-config.sh: the key must go through a curl config on stdin"
grep -q '在你改密码之前，服务器上的 root（包括我们）可以用 `.env` 里的初始密码以管理员身份登录' "$ROOT/deploy/sub2api/OWNER-GUIDE.md" || bad "OWNER-GUIDE: the owner must be told root can log in until the admin password is changed"
grep -q '顺序不能换：先接受承诺，再建密钥' "$ROOT/deploy/sub2api/RUNBOOK.md" "$ROOT/deploy/sub2api/OWNER-GUIDE.md" || bad "RUNBOOK/OWNER-GUIDE: accept before creating the key"
# upstream proxy s-old-socks5 (coco 2026-12-22): gated copy, never direct, checked before the switch
SP="$ROOT/deploy/sub2api/ops/sold-proxy-copy.sh"
grep -q '^\[ "${1:-}" = --sheet-approved \] ||' "$SP" || bad "sold-proxy-copy.sh must refuse without --sheet-approved"
grep -Eq '^[^#]*(echo|printf|cat)[^#]*\$tmp' "$SP" && bad "sold-proxy-copy.sh must not print the copied proxy"
grep -q '只有 coco 确认业主批准的上线确认单上有“worker 从 S-old 库复制代理凭据”这一行，才运行；在那之前谁都不读这份凭据，只读也不行。' "$ROOT/deploy/sub2api/RUNBOOK.md" || bad "RUNBOOK step 1: the gate on the proxy credential copy is missing"
grep -q '探测失败就停下报告，不把账号改成直连。' "$ROOT/deploy/sub2api/RUNBOOK.md" || bad "RUNBOOK step 1: a failed probe must stop, never direct"
grep -q 'do not switch the account to direct egress' "$AC" && ! grep -q '"direct"' "$AC" || bad "admin-config.sh: a failed probe must stop and nothing may set direct egress"
grep -q "name <> 's-old-socks5'" "$CM" || bad "check-models.sh must require s-old-socks5 on every active account"
grep -q '`到期回退` 选“不回退”' "$ROOT/deploy/sub2api/OWNER-GUIDE.md" || bad "OWNER-GUIDE: the owner fallback entry s-old-socks5 with no fallback is missing"
grep -q 'scoped_admin_api_keys' "$CM" && grep -q "key = 'admin_api_key'" "$CM" || bad "check-models.sh must fail while an admin key is still usable"
grep -q "sudo bash -c 'umask 077; IFS= read -rs k; printf \"%s\\\\n\" \"\$k\" > /root/fluxgate-step1.key'" "$ROOT/deploy/sub2api/RUNBOOK.md" "$ROOT/deploy/sub2api/OWNER-GUIDE.md" || bad "RUNBOOK/OWNER-GUIDE: the key handover command is missing or changed"
grep -q 'ssh -N -L 18092:127.0.0.1:18092 fluxgate' "$ROOT/deploy/sub2api/OWNER-GUIDE.md" || bad "OWNER-GUIDE A: the tunnel must target the CSP listener 18092"
grep -q 'ssh -N -L 18090:' "$ROOT/deploy/sub2api/OWNER-GUIDE.md" "$ROOT/deploy/sub2api/RUNBOOK.md" && bad "OWNER-GUIDE/RUNBOOK: the admin tunnel still targets 18090 (no second CSP)"
# No client at launch (owner 2026-12-23): nothing tells anyone to install or download a client,
# and the owner's acceptance is the website flow (QA 1.7).
grep -Eq '0847a287|Fluxgate-Setup-0\.6\.6|Get-FileHash|SHA256SUMS' "$ROOT/deploy/sub2api/OWNER-GUIDE.md" && bad "OWNER-GUIDE: the client install note must be gone"
grep -Eq '0847a287|Get-FileHash|owner-install-note' "$ROOT/deploy/sub2api/RUNBOOK.md" && bad "RUNBOOK: the client install note must be gone"
for f in OWNER-GUIDE.md RUNBOOK.md; do
  grep -q '1\.7 业主验收（网页流程' "$ROOT/deploy/sub2api/$f" || bad "$f: the website acceptance (QA 1.7) is missing"
  grep -q '用 Claude Code 发一次请求。' "$ROOT/deploy/sub2api/$f" && grep -q 'claude -p "你好" --model claude-sonnet-5 ' "$ROOT/deploy/sub2api/$f" || bad "$f: acceptance step 3 must use Claude Code (the group refuses everything else)"
done
og_acc=$(awk '/^用时：/{p=1} /^## B\./{p=0} p' "$ROOT/deploy/sub2api/OWNER-GUIDE.md")
rb_acc=$(awk '/^   用时：/{p=1} /^5\. \*\*失败时\*\*/{p=0} p' "$ROOT/deploy/sub2api/RUNBOOK.md" | sed 's/^   //')
[ -n "$og_acc" ] && [ "$og_acc" = "$rb_acc" ] || bad "OWNER-GUIDE C and RUNBOOK section 10 step 4 (1.7 acceptance) must be identical"
NR="$ROOT/deploy/sub2api/NOTICE-AND-REFUNDS.md"
grep -q '旧版 Fluxgate 桌面客户端也将停止使用，新版客户端上线后可在官网下载。' "$NR" || bad "NOTICE-AND-REFUNDS: the notice draft must say 新版客户端上线后可在官网下载 (owner 2026-12-23)"
grep -q '目前不提供客户端下载' "$NR" && bad "NOTICE-AND-REFUNDS: 目前不提供客户端下载 was replaced on 2026-12-23"
grep -q '我们将于美东时间 2026 年 12 月 24 日切换到新的 API 网关' "$NR" && grep -q '请在美东时间 2027 年 1 月 14 日前登录新账号' "$NR" || bad "NOTICE-AND-REFUNDS: T and D must be filled in (2026-12-24 and 2027-01-14, US Eastern)"
grep -q '【T\|【D\|T 减 7 天\|T 减 24 小时' "$NR" && bad "NOTICE-AND-REFUNDS: no T/D placeholder or old schedule row (the owner shortened it to the evening before)"
grep -q '切换前一晚' "$NR" || bad "NOTICE-AND-REFUNDS: the notice goes out the evening before the switch"
grep -q '除我们为本次申请发给您的核验码外，请勿发送密码、API key 或任何网站发来的验证码。' "$ROOT/deploy/sub2api/NOTICE-AND-REFUNDS.md" || bad "NOTICE-AND-REFUNDS: the do-not-send sentence must stay (security item 4)"
# the only new-client text allowed is 新版客户端上线后可在官网下载 (owner 2026-12-23); no promise or link beyond it
sed 's/新版客户端上线后可在官网下载//g' "$NR" | grep -Eq '不再提供|新版客户端|下载新版' && bad "NOTICE-AND-REFUNDS: no other text about a new client or downloading it"
for row in '不提供任何安装包，旧版本也不提供' '全站爬一遍' '新站没有客户端下载入口'; do
  grep -q "$row" "$ROOT/deploy/sub2api/RUNBOOK.md" || bad "RUNBOOK 9.5: '$row' missing"
done
# Old-client notice (security 2026-12-23 items 1 and 4): static, no script, no token, no fluxgate://,
# asks nobody for a key, says nothing about a new client.
up="$ROOT/deploy/sub2api-cutover/compat/desktop-upgrade.html"
grep -q '<h1>此版本已停用</h1>' "$up" && grep -q '请到 fluxgate.tech 网页注册并领取 key 使用。' "$up" || bad "desktop-upgrade.html: the discontinued notice text is missing"
grep -Eiq '<script|<form|<iframe|fluxgate://|token|下载|download|新版|new version|发送|send' "$up" && bad "desktop-upgrade.html: script, form, token, fluxgate://, download, new-version or send wording found"
grep -rIl 'fluxgate://' "$ROOT/deploy/sub2api-cutover/nginx" "$ROOT/deploy/sub2api-cutover/compat" "$ROOT/deploy/sub2api/qa" && bad "fluxgate:// must not appear in any nginx config or compat page (security item 1)"
grep -q 'getent group fluxgate-backup' "$ROOT/deploy/sub2api/RUNBOOK.md" || bad "RUNBOOK section 2: the 0640 backup conditions (pull group holds only fluxgate-pull) are missing"
# end-of-step-0 listener check (security): only 127.0.0.1:18090/18092, outside probe, modes, undo
rb1x=$(sed -n '/^\*\*第 0 步结束时的监听检查\*\*/,/^5\. /p' "$ROOT/deploy/sub2api/RUNBOOK.md")
for want in 'sudo ss -ltnp' '127.0.0.1:18090` 和 `127.0.0.1:18092' '--connect-timeout 5' 'curl -sI https://fluxgate.tech/' "stat -c '%a %U:%G %n' /opt/fluxgate-sub2api/.env" '业主第 1 步之前不打开 SSH 隧道' 'sudo docker compose down' '公网 IPv6'; do
  printf '%s' "$rb1x" | grep -qF -- "$want" || bad "RUNBOOK section 1: the end-of-step-0 listener check lacks: $want"
done
grep -Eqi '^[^#]*proxy_hide_header[[:space:]]+Content-Security-Policy' "$CUT/nginx/fluxgate-sub2api.conf" "$PH" && bad "nginx hides sub2api's own CSP"
[ "$(grep -c 'hdr:^content-security-policy:.*nonce-' "$ROOT/tools/deploy-check/cutover-urls.tsv")" -ge 2 ] || bad "cutover-urls.tsv: CSP header rows missing for both hosts"
# B1 (security review of PR #46): every location that returns a public-site HTML page includes
# the shared snippet with the CSP and nosniff (nginx add_header in a location replaces the
# inherited ones, so each location must include it); /site/ assets send nosniff. The sub2api
# SPA sends its own nonce CSP (L6 above). The QA front reuses the same files.
SH="$CUT/nginx/fluxgate-site-headers.conf"
grep -q "^add_header Content-Security-Policy \"default-src 'none'; script-src 'self';.*frame-ancestors 'none'; base-uri 'none'\" always;" "$SH" || bad "fluxgate-site-headers.conf: site CSP missing or changed"
grep -q '^add_header X-Content-Type-Options "nosniff" always;' "$SH" || bad "fluxgate-site-headers.conf: nosniff missing"
for f in "$CUT/nginx/fluxgate-static.conf" "$CUT/nginx/fluxgate-sub2api.conf" "$CUT/nginx/fluxgate-maintenance.conf" "$ROOT/deploy/sub2api/qa/front-server.inc"; do
  out=$(awk '
    function flush() { if (html && !inc) print "location without the site headers snippet: " hdr; inloc=0 }
    { line=$0; sub(/#.*/, "", line) }
    !inloc && line ~ /^[ \t]*location[ \t]/ { inloc=1; depth=0; html=0; inc=0; hdr=line; if (line ~ /\.html/ && line !~ /return 30[12]/) html=1 }
    inloc {
      if (line ~ /try_files[^;]*\.html/ || line ~ /^[ \t]*index[ \t][^;]*\.html/) html=1
      if (line ~ /include[ \t]+[^;]*fluxgate-site-headers\.conf;/) inc=1
      n=gsub(/\{/, "{", line); m=gsub(/\}/, "}", line); depth+=n-m
      if (depth<=0 && (n>0 || m>0)) flush()
    }' "$f")
  [ -z "$out" ] || bad "$f: $out (B1)"
done
grep -A4 'location \^~ /site/ {' "$CUT/nginx/fluxgate-static.conf" | grep -q 'include snippets/fluxgate-site-headers.conf;' || bad "fluxgate-static.conf: /site/ must include the site headers (nosniff, B1)"
for m in sub2api maintenance; do
  grep -A5 'location = / {' "$CUT/nginx/fluxgate-$m.conf" | grep -q 'include snippets/fluxgate-site-headers.conf;' || bad "fluxgate-$m.conf: location = / without the site headers (B1)"
  # SITE-DEPLOY.md:69: a location with its own add_header loses the server-level X-Fluxgate-Mode.
  grep -A5 'location = / {' "$CUT/nginx/fluxgate-$m.conf" | grep -q "add_header X-Fluxgate-Mode \"$m\" always;" || bad "fluxgate-$m.conf: location = / must repeat X-Fluxgate-Mode $m"
done
for p in / /home.html /models.html /docs.html /playground.html /connect.html; do
  grep -q "^GET	$p	200	-	hdr:^content-security-policy:.*default-src 'none'" "$ROOT/tools/deploy-check/cutover-urls.tsv" || bad "cutover-urls.tsv: no CSP row for $p (B1)"
  grep -qF "GET	$p	200	-	hdr:^x-content-type-options: *nosniff	" "$ROOT/tools/deploy-check/cutover-urls.tsv" || bad "cutover-urls.tsv: no nosniff row for $p (B1)"
done
grep -q "^GET	/site/[^	]*	200	-	hdr:^x-content-type-options: \\*nosniff	" "$ROOT/tools/deploy-check/cutover-urls.tsv" || bad "cutover-urls.tsv: no nosniff row for a /site/ asset (B1)"
for p in $(sed -n 's/^GET	\(\/site\/[^	]*\)	200	.*/\1/p' "$ROOT/tools/deploy-check/cutover-urls.tsv"); do
  [ -f "$ROOT/site/public$p" ] || bad "cutover-urls.tsv: $p is not in site/public"
done
# Keys responses are never cached (security, improvement to B1); the location keeps the mode header.
grep -A3 'location \^~ /api/v1/keys {' "$CUT/nginx/fluxgate-sub2api.conf" | grep -q 'add_header Cache-Control "no-store" always;' || bad "fluxgate-sub2api.conf: /api/v1/keys without Cache-Control no-store"
grep -A4 'location \^~ /api/v1/keys {' "$CUT/nginx/fluxgate-sub2api.conf" | grep -q 'add_header X-Fluxgate-Mode "sub2api" always;' || bad "fluxgate-sub2api.conf: /api/v1/keys must repeat X-Fluxgate-Mode"
grep -qF "GET	/api/v1/keys	401	sub2api	hdr:^cache-control: *no-store	" "$ROOT/tools/deploy-check/cutover-urls.tsv" || bad "cutover-urls.tsv: no no-store row for /api/v1/keys"
# The playground streams /v1/chat/completions: every /v1/ location proxies through the snippet,
# which turns response buffering off.
grep -q '^proxy_buffering off;' "$CUT/nginx/fluxgate-sub2api-proxy.conf" || bad "fluxgate-sub2api-proxy.conf: proxy_buffering off missing (playground streaming)"
grep -A3 'location \^~ /v1/ {' "$CUT/nginx/fluxgate-sub2api.conf" | grep -q 'include snippets/fluxgate-sub2api-proxy.conf;' || bad "fluxgate-sub2api.conf: /v1/ must use the proxy snippet (unbuffered)"
grep -q 'location ~ \^/(models|home|docs|playground|connect)\\.html\$ {' "$CUT/nginx/fluxgate-static.conf" || bad "fluxgate-static.conf: playground.html must be a site page (PR #48)"
# L9: the URL table covers the admin host.
[ "$(grep -c '	admin:/' "$ROOT/tools/deploy-check/cutover-urls.tsv")" -ge 30 ] || bad "cutover-urls.tsv: admin host rows missing"
# I1c: during the freeze the desktop API (/api/v1/) is a retryable 503, not 404.
grep -A4 'location \^~ /api/v1/ {' "$CUT/nginx/fluxgate-maintenance.conf" | grep -q 'return 503' || bad "maintenance: /api/v1/ must answer a retryable 503"
# L7: limit_req rejections are not written to error_log at the default level.
grep -Eq '^limit_req_log_level warn;' "$CUT/nginx/fluxgate-limits.conf" || bad "fluxgate-limits.conf: limit_req_log_level warn missing (L7)"
# G4: T (new isolated sub2api) compose and no pre-open nginx path to it.
TC="$CUT/target/docker-compose.yml"
grep -q '^name: fluxgate-sub2api-t$' "$TC" || bad "T compose: project name must be fixed to fluxgate-sub2api-t"
grep -Eq '^[^#]*BIND_HOST' "$TC" && bad "T compose: BIND_HOST override is not allowed"
tdummy='T_SUB2API_IMAGE=weishaw/sub2api@sha256:2fae951d1050f0e0d4d62c1691af9ff919439201f3fec0b5ab7f4aefee83a8fa T_POSTGRES_PASSWORD=x T_REDIS_PASSWORD=x T_JWT_SECRET=x T_TOTP_ENCRYPTION_KEY=x T_ADMIN_EMAIL=a@example.test T_ADMIN_PASSWORD=x T_UPSTREAM_HOSTS=api.anthropic.com'
trender=$(env $tdummy docker compose --env-file /dev/null -f "$TC" config 2>&1) || bad "T compose does not render: $trender"
npub=$(printf '%s\n' "$trender" | grep -c 'published:' || true)
nloop=$(printf '%s\n' "$trender" | grep -c 'host_ip: 127.0.0.1' || true)
[ "$npub" = 1 ] && [ "$nloop" = 1 ] || bad "T compose: expected exactly one published port, on 127.0.0.1 (published=$npub loopback=$nloop)"
printf '%s\n' "$trender" | grep -q 'published: "18090"' || bad "T compose: published port must be 18090"
printf '%s\n' "$trender" | grep -q 'new-api_default' && bad "T compose: joined to new-api_default"
printf '%s\n' "$trender" | grep -q 'SECURITY_URL_ALLOWLIST_ENABLED: "true"' || bad "T compose: URL allowlist not on"
printf '%s\n' "$trender" | grep -q 'RUN_MODE: standard' || bad "T compose: RUN_MODE must be standard (L4)"
printf '%s\n' "$trender" | grep -q 'SECURITY_CSP_ENABLED: "true"' || bad "T compose: sub2api CSP must be on (L6)"
tsvc=$(printf '%s\n' "$trender" | awk '/^[a-z]/{f=($0=="services:")} f')
[ "$(printf '%s\n' "$tsvc" | grep -c 'max-size: 20m')" = 3 ] && [ "$(printf '%s\n' "$tsvc" | grep -c 'driver: json-file')" = 3 ] || bad "T compose: every service needs capped json-file logging (L5)"
for v in T_POSTGRES_PASSWORD T_REDIS_PASSWORD T_JWT_SECRET T_TOTP_ENCRYPTION_KEY T_ADMIN_PASSWORD T_SUB2API_IMAGE; do
  (env $tdummy env -u "$v" docker compose --env-file /dev/null -f "$TC" config -q) >/dev/null 2>&1 && bad "T compose renders without $v"
done
for f in "$CUT/nginx/fluxgate-maintenance.conf" "$CUT/nginx/pool.maintenance.conf" "$CUT/nginx/pool.live.conf" \
         "$CUT/nginx/fluxgate-static.conf" "$CUT/nginx/fluxgate-retired.conf" "$CUT/drill/pre-cutover/fluxgate" "$ROOT"/deploy/nginx/*; do
  grep -Eq '^[^#]*:18090' "$f" && bad "$f (a pre-open site) points to T port 18090"
done
grep -Eq '^proxy_pass http://127\.0\.0\.1:18090;' "$CUT/nginx/fluxgate-sub2api-proxy.conf" || bad "post-open proxy snippet must point to T (127.0.0.1:18090)"
grep -Eq '^[^#]*proxy_pass http://127\.0\.0\.1:8080;' "$CUT/nginx/pool.live.conf" || bad "pool.live.conf (S-old site, rollback target) must keep 8080"
# artifacts.sha256 is current (preflight re-checks it on the host).
(cd "$CUT" && sha256sum -c --quiet artifacts.sha256) || bad "deploy/sub2api-cutover/artifacts.sha256 is stale (regenerate: see README §1)"
test "$fail" = 0 || exit 1

echo "== nginx -t: cutover site configs ($NGINX_IMAGE)"
le2="$WORK/letsencrypt2"
cp -R "$le" "$le2"
mkdir -p "$le2/live/sub2api.fluxgate.tech"
cp "$le/live/fluxgate.tech/"*.pem "$le2/live/sub2api.fluxgate.tech/"
for site in fluxgate-sub2api.conf fluxgate-maintenance.conf; do
  for pool in pool.hardened.conf pool.maintenance.conf; do
    echo "-- $site + $pool"
    docker run --rm \
      -v "$CUT/nginx/fluxgate-limits.conf:/etc/nginx/conf.d/00-fluxgate-limits.conf:ro" \
      -v "$CUT/nginx/$site:/etc/nginx/conf.d/fluxgate.conf:ro" \
      -v "$CUT/nginx/$pool:/etc/nginx/conf.d/pool.conf:ro" \
      -v "$CUT/nginx/fluxgate-admin-tunnel.conf:/etc/nginx/conf.d/fluxgate-admin-tunnel.conf:ro" \
      -v "$CUT/nginx/fluxgate-static.conf:/etc/nginx/snippets/fluxgate-static.conf:ro" \
      -v "$CUT/nginx/fluxgate-site-headers.conf:/etc/nginx/snippets/fluxgate-site-headers.conf:ro" \
      -v "$CUT/nginx/fluxgate-retired.conf:/etc/nginx/snippets/fluxgate-retired.conf:ro" \
      -v "$CUT/nginx/fluxgate-sub2api-proxy.conf:/etc/nginx/snippets/fluxgate-sub2api-proxy.conf:ro" \
      -v "$CUT/nginx/fluxgate-sub2api-rootapi.conf:/etc/nginx/snippets/fluxgate-sub2api-rootapi.conf:ro" \
      -v "$CUT/nginx/fluxgate-no-cred-query.conf:/etc/nginx/snippets/fluxgate-no-cred-query.conf:ro" \
      -v "$le2:/etc/letsencrypt:ro" \
      "$NGINX_IMAGE" nginx -t -q
  done
done
echo "-- pool.hardened.conf with the operator allow-list enabled"
sed '/^    return 403;/d; s|^    include snippets/fluxgate-no-cred-query.conf;|&\n    include snippets/fluxgate-admin-allow.conf;|' "$CUT/nginx/pool.hardened.conf" > "$WORK/pool.allow.conf"
grep -q '^ *include snippets/fluxgate-admin-allow.conf;' "$WORK/pool.allow.conf" || { echo "allow-list include not found in pool.hardened.conf" >&2; exit 1; }
docker run --rm \
  -v "$CUT/nginx/fluxgate-limits.conf:/etc/nginx/conf.d/00-fluxgate-limits.conf:ro" \
  -v "$WORK/pool.allow.conf:/etc/nginx/conf.d/pool.conf:ro" \
  -v "$CUT/nginx/fluxgate-admin-tunnel.conf:/etc/nginx/conf.d/fluxgate-admin-tunnel.conf:ro" \
  -v "$CUT/nginx/fluxgate-sub2api.conf:/etc/nginx/conf.d/fluxgate.conf:ro" \
  -v "$CUT/nginx/fluxgate-static.conf:/etc/nginx/snippets/fluxgate-static.conf:ro" \
  -v "$CUT/nginx/fluxgate-site-headers.conf:/etc/nginx/snippets/fluxgate-site-headers.conf:ro" \
  -v "$CUT/nginx/fluxgate-retired.conf:/etc/nginx/snippets/fluxgate-retired.conf:ro" \
  -v "$CUT/nginx/fluxgate-sub2api-proxy.conf:/etc/nginx/snippets/fluxgate-sub2api-proxy.conf:ro" \
  -v "$CUT/nginx/fluxgate-sub2api-rootapi.conf:/etc/nginx/snippets/fluxgate-sub2api-rootapi.conf:ro" \
  -v "$CUT/nginx/fluxgate-no-cred-query.conf:/etc/nginx/snippets/fluxgate-no-cred-query.conf:ro" \
  -v "$CUT/nginx/fluxgate-admin-allow.conf.example:/etc/nginx/snippets/fluxgate-admin-allow.conf:ro" \
  -v "$le2:/etc/letsencrypt:ro" \
  "$NGINX_IMAGE" nginx -t -q

echo "== old client downloads closed (QA 9.5, security items 2 and 3), /client/ (owner 2026-12-24): real nginx, files on disk"
for l in 'location ^~ /download/ { return 404; }' 'location ^~ /downloads/ { return 404; }' 'location = /download { return 404; }' 'location = /downloads { return 404; }'; do
  grep -qxF "$l" "$CUT/nginx/fluxgate-static.conf" || { echo "fluxgate-static: '$l' missing" >&2; exit 1; }
done
grep -Eq 'root|alias|try_files' <<EOF_DL && { echo "fluxgate-static: a download location still serves files" >&2; exit 1; }
$(grep -E '/downloads?' "$CUT/nginx/fluxgate-static.conf" | grep -v '^#')
EOF_DL
DL="$WORK/dl"; mkdir -p "$DL/www/download" "$DL/www/downloads/fluxgate-agent/tools" "$DL/www/site" "$DL/conf"
# Files a careless upload could leave on disk: none of them may be served.
printf '{"version":"0.0.0-fixture"}\n' > "$DL/www/download/latest.json"
for n in Fluxgate-Setup-latest-x64.exe Fluxgate-Setup-0.6.6-x64.exe Fluxgate-Setup-0.6.3-r3-x64.exe; do printf 'fixture installer\n' > "$DL/www/download/$n"; done
(cd "$DL/www/download" && sha256sum ./*.exe > SHA256SUMS.txt)
printf '{"schema":1,"tools":{}}\n' > "$DL/www/downloads/fluxgate-agent/tools/tool-versions.json"
printf '{"version":"0.0.0-fixture"}\n' > "$DL/www/downloads/fluxgate-agent/latest.json"
printf '<!doctype html><title>Fluxgate</title><script src="/site/app.js"></script><a href="/register">注册</a><a href="https://www.usebruno.com/downloads">Bruno</a>\n' > "$DL/www/home.html"
for n in models docs playground connect; do cp "$DL/www/home.html" "$DL/www/$n.html"; done
printf 'const a="/register";\n' > "$DL/www/site/app.js"
chmod -R a+rX "$DL"
printf 'server {\n    listen 8080;\n    server_name _;\n    include snippets/fluxgate-static.conf;\n    location = / { root /var/www/fluxgate; try_files /home.html =404; }\n    location / { default_type text/html; return 200 "<html><div id=\\"app\\"></div>spa</html>"; }\n}\n' > "$DL/conf/dl.conf"
dl_run() { docker run -d -p 127.0.0.1::8080 -v "$DL/conf:/etc/nginx/conf.d:ro" -v "$DL/www:/var/www/fluxgate:ro" \
  -v "$1:/etc/nginx/snippets/fluxgate-static.conf:ro" \
  -v "$CUT/nginx/fluxgate-site-headers.conf:/etc/nginx/snippets/fluxgate-site-headers.conf:ro" "$NGINX_IMAGE"; }
dlc=$(dl_run "$CUT/nginx/fluxgate-static.conf"); sleep 2; dlport=$(docker port "$dlc" 8080/tcp | head -1 | sed 's/.*://')
dlrc=0; UPDATE_PATHS=/download/fg-update-probe.json sh "$ROOT/tools/deploy-check/download-check.sh" "http://127.0.0.1:$dlport" || dlrc=1
# negative 1: a site page linking a download must fail
printf '<!doctype html><a href="/#download">下载</a>\n' > "$DL/www/docs.html"
sh "$ROOT/tools/deploy-check/download-check.sh" "http://127.0.0.1:$dlport" >/dev/null 2>&1 && { echo "download-check passed with a #download link on a page (negative case)" >&2; dlrc=1; }
cp "$DL/www/home.html" "$DL/www/docs.html"
# the Windows client under /client/: publish-client.sh writes the files, the real nginx serves them
PUB="$CUT/scripts/publish-client.sh"; CD="$DL/www/client"; dlc_url="http://127.0.0.1:$dlport"
pub() { CLIENT_DIR="$CD" bash "$PUB" "$@"; }
dcheck() { sh "$ROOT/tools/deploy-check/download-check.sh" "$dlc_url" >/dev/null 2>&1; }
CLIENT=none dcheck || { echo "download-check failed with nothing published" >&2; dlrc=1; }
CLIENT=published dcheck && { echo "download-check CLIENT=published passed with nothing published (negative case)" >&2; dlrc=1; }
mkdir -p "$DL/in"; e1="$DL/in/Fluxgate-Setup-9.8.7-x64.exe"; e2="$DL/in/Fluxgate-Setup-9.8.6-x64.exe"
printf 'MZ fixture 1' > "$e1"; printf 'MZ fixture two' > "$e2"; cp "$e1" "$DL/in/Fluxgate-Setup-9.8.7-qa-1-x64.exe"; cp "$e1" "$DL/in/Fluxgate-Setup-9.8.5-x64.exe"; printf 'text' > "$DL/in/Fluxgate-Setup-9.8.4-x64.exe"
h() { sha256sum "$1" | cut -d' ' -f1; }
pub publish "$e1" "$(h "$e2")" >/dev/null 2>&1 && { echo "publish-client accepted a wrong SHA-256" >&2; dlrc=1; }
pub publish "$DL/in/Fluxgate-Setup-9.8.7-qa-1-x64.exe" "$(h "$e1")" >/dev/null 2>&1 && { echo "publish-client accepted a test build" >&2; dlrc=1; }
pub publish "$DL/in/Fluxgate-Setup-9.8.4-x64.exe" "$(h "$DL/in/Fluxgate-Setup-9.8.4-x64.exe")" >/dev/null 2>&1 && { echo "publish-client accepted a file that is not a program" >&2; dlrc=1; }
pub publish "$e1" "$(h "$e1")" 2026-02-30 >/dev/null 2>&1 && { echo "publish-client accepted a date that does not exist" >&2; dlrc=1; }
[ -z "$(ls -A "$CD" 2>/dev/null)" ] || { echo "a refused publish left files behind: $(ls -A "$CD")" >&2; dlrc=1; }
pub publish "$e1" "$(h "$e1")" 2026-12-24 >/dev/null || dlrc=1
CLIENT=published CLIENT_FULL=1 sh "$ROOT/tools/deploy-check/download-check.sh" "$dlc_url" || dlrc=1
CLIENT=none dcheck && { echo "download-check CLIENT=none passed with a published client (negative case)" >&2; dlrc=1; }
pub publish "$e2" "$(h "$e2")" 2026-12-25 >/dev/null && CLIENT=published CLIENT_FULL=1 dcheck || { echo "publishing another version failed" >&2; dlrc=1; }
[ "$(wc -l < "$CD/SHA256SUMS.txt")" = 2 ] || { echo "SHA256SUMS.txt must list both installers" >&2; dlrc=1; }
printf 'MZ changed' > "$DL/in/again"; mkdir -p "$DL/in/b"; mv "$DL/in/again" "$DL/in/b/Fluxgate-Setup-9.8.7-x64.exe"
pub publish "$DL/in/b/Fluxgate-Setup-9.8.7-x64.exe" "$(h "$DL/in/b/Fluxgate-Setup-9.8.7-x64.exe")" >/dev/null 2>&1 && { echo "publish-client replaced a published installer" >&2; dlrc=1; }
# a file that does not match its manifest, and names that are never served
cp "$CD/Fluxgate-Setup-9.8.6-x64.exe" "$DL/in/keep"; printf 'x' >> "$CD/Fluxgate-Setup-9.8.6-x64.exe"
dcheck && { echo "download-check passed with a changed installer (negative case)" >&2; dlrc=1; }
cp "$DL/in/keep" "$CD/Fluxgate-Setup-9.8.6-x64.exe"
printf 'x' > "$CD/notes.txt"; printf 'MZ' > "$CD/Fluxgate-Setup-latest-x64.exe"; printf 'MZ' > "$CD/Fluxgate-Setup-0.7.0-qa-1-x64.exe"
for n in notes.txt Fluxgate-Setup-latest-x64.exe Fluxgate-Setup-0.7.0-qa-1-x64.exe ../download/latest.json; do
  [ "$(curl -s --path-as-is -o /dev/null -w '%{http_code}' "$dlc_url/client/$n")" = 404 ] || { echo "/client/$n is served" >&2; dlrc=1; }
done
rm -f "$CD/notes.txt" "$CD/Fluxgate-Setup-latest-x64.exe" "$CD/Fluxgate-Setup-0.7.0-qa-1-x64.exe"
pub withdraw >/dev/null && CLIENT=none dcheck || { echo "withdraw did not remove the client" >&2; dlrc=1; }
printf 'const w={href:"/download/Fluxgate-Setup-0.6.3-r3-x64.exe"};\n' > "$DL/www/site/app.js"
sh "$ROOT/tools/deploy-check/download-check.sh" "http://127.0.0.1:$dlport" >/dev/null 2>&1 && { echo "download-check passed with an installer reference in site JS (negative case)" >&2; dlrc=1; }
printf 'const a="/register";\n' > "$DL/www/site/app.js"
docker rm -f "$dlc" >/dev/null
# negative 2: the old serving rules (files from disk) must fail
sed 's|^location \^~ /download/ { return 404; }|location ^~ /download/ { root /var/www/fluxgate; try_files $uri =404; }|' "$CUT/nginx/fluxgate-static.conf" > "$DL/static-serving.conf"
dlc=$(dl_run "$DL/static-serving.conf"); sleep 2; dlport=$(docker port "$dlc" 8080/tcp | head -1 | sed 's/.*://')
sh "$ROOT/tools/deploy-check/download-check.sh" "http://127.0.0.1:$dlport" >/dev/null 2>&1 && { echo "download-check passed while /download/ serves files (negative case)" >&2; dlrc=1; }
docker rm -f "$dlc" >/dev/null
[ "$dlrc" = 0 ] || { echo "download checks failed" >&2; exit 1; }

echo "== old desktop client, /pricing, relative redirects, credentials in the query: real nginx, production site config"
grep -q 'absolute_redirect off;' "$CUT/nginx/fluxgate-sub2api.conf" || { echo "fluxgate-sub2api.conf: absolute_redirect off missing" >&2; exit 1; }
for f in "$CUT"/nginx/*.conf "$ROOT/deploy/sub2api/qa/front.conf"; do
  ns=$(grep -c '^server {' "$f" || true); na=$(grep -c '^    absolute_redirect off;' "$f" || true)
  [ "$ns" = "$na" ] || { echo "$f: $ns server blocks but $na absolute_redirect off" >&2; exit 1; }
  case "$f" in */front.conf) continue ;; esac
  ne=$(grep -c '^    error_log /var/log/nginx/error.log crit;' "$f" || true)
  [ "$ns" = "$ne" ] || { echo "$f: $ns server blocks but $ne 'error_log ... crit' (QA 7.5: no per-request error lines)" >&2; exit 1; }
done
grep -q '^error_log /var/log/nginx/error.log crit;' "$CUT/nginx/fluxgate-limits.conf" || { echo "fluxgate-limits.conf: http-level error_log crit missing" >&2; exit 1; }
grep -q '^error_log /var/log/nginx/fg-error.log crit;' "$ROOT/deploy/sub2api/qa/front-server.inc" || { echo "QA front: error_log crit missing" >&2; exit 1; }
# The QA front (18091) carries verbatim copies of the credential-query maps and snippet.
cq_maps() { awk '/^map \$args \$fg_cred_in_query/{p=1} p{print} p&&/^map "\$fg_api_path/{q=1} q&&/^}$/{exit}' "$1"; }
[ -n "$(cq_maps "$CUT/nginx/fluxgate-limits.conf")" ] || { echo "fluxgate-limits.conf: credential-query maps missing" >&2; exit 1; }
[ "$(cq_maps "$CUT/nginx/fluxgate-limits.conf")" = "$(cq_maps "$ROOT/deploy/sub2api/qa/front.conf")" ] || { echo "QA front.conf: credential-query maps differ from fluxgate-limits.conf" >&2; exit 1; }
cq_snip=$(grep -v '^#' "$CUT/nginx/fluxgate-no-cred-query.conf")
CQ_SNIP="$cq_snip" awk 'BEGIN{n=split(ENVIRON["CQ_SNIP"],L,"\n")} {buf[NR]=$0} END{for(i=1;i<=NR-n+1;i++){ok=1; for(j=1;j<=n;j++) if(buf[i+j-1]!=L[j]){ok=0;break}; if(ok) exit 0}; exit 1}' "$ROOT/deploy/sub2api/qa/front-server.inc" || { echo "QA front-server.inc: credential-query snippet differs from fluxgate-no-cred-query.conf" >&2; exit 1; }
grep -q '^proxy_set_header X-Request-ID \$request_id;' "$CUT/nginx/fluxgate-sub2api-proxy.conf" || { echo "proxy snippet: X-Request-ID \$request_id missing" >&2; exit 1; }
for v in status upstream_status upstream_addr request_time upstream_response_time body_bytes_sent request_length request_id; do
  echo "$fmt" | grep -q "\$$v" || { echo "fg_noquery: \$$v missing (diagnostics replace the error log)" >&2; exit 1; }
done
grep -q '^proxy_buffer_size 16k;' "$CUT/nginx/fluxgate-sub2api-proxy.conf" || { echo "proxy snippet: proxy_buffer_size 16k missing (logout headers are about 4.2 KB)" >&2; exit 1; }
# Credentials in an API query string are refused at SERVER level (before location selection and
# the 413 check) in both servers that proxy to sub2api; the SPA and email-unsubscribe stay exempt.
for f in fluxgate-sub2api.conf pool.hardened.conf; do
  grep -q '^    include snippets/fluxgate-no-cred-query.conf;' "$CUT/nginx/$f" || { echo "$f: server-level include of fluxgate-no-cred-query.conf missing" >&2; exit 1; }
done
grep -q '^    /api/v1/settings/email-unsubscribe 0;' "$CUT/nginx/fluxgate-limits.conf" || { echo "fluxgate-limits.conf: email-unsubscribe exemption missing" >&2; exit 1; }
[ "$(sha256sum "$CUT/compat/desktop-upgrade.html" | cut -d' ' -f1)" = 898596150cd8f18062a7e1ae49325fcca39d6cd5633c63aabbbf2cedbbf62cbd ] || { echo "compat/desktop-upgrade.html is not the reviewed discontinued notice (sha256)" >&2; exit 1; }
CW="$WORK/compat"; mkdir -p "$CW/www/compat" "$CW/www/brand" "$CW/stub"; cp "$CUT/compat/desktop-upgrade.html" "$CW/www/compat/"; chmod -R a+rX "$CW"
# stand-in for sub2api on 127.0.0.1:18090 inside the container, so proxied paths answer 200 (no 502
# lines in error_log) and the log assertion sees only what nginx itself writes
printf 'server {\n    listen 127.0.0.1:18090;\n    access_log off;\n    location / { default_type text/html; return 200 "<html>stub</html>"; }\n    location = /api/v1/fg-force-502 { return 444; }\n    location = /login { add_header Content-Security-Policy "default-src '"'"'self'"'"'; script-src '"'"'self'"'"' '"'"'nonce-stub'"'"' https://static.airwallex.com" always; default_type text/html; return 200 "<html><head></head>stub login</html>"; }\n}\n' > "$CW/stub/zz-stub-upstream.conf"
mkfifo "$CW/www/brand/fg-test-fifo"   # request-scoped crit message, the known residual
cc=$(docker run -d -p 127.0.0.1::443 \
  -v "$CW/stub/zz-stub-upstream.conf:/etc/nginx/conf.d/zz-stub-upstream.conf:ro" \
  -v "$CUT/nginx/fluxgate-limits.conf:/etc/nginx/conf.d/00-fluxgate-limits.conf:ro" \
  -v "$CUT/nginx/fluxgate-sub2api.conf:/etc/nginx/conf.d/fluxgate.conf:ro" \
  -v "$CUT/nginx/fluxgate-admin-tunnel.conf:/etc/nginx/conf.d/fluxgate-admin-tunnel.conf:ro" \
  -v "$CUT/nginx/fluxgate-static.conf:/etc/nginx/snippets/fluxgate-static.conf:ro" \
  -v "$CUT/nginx/fluxgate-site-headers.conf:/etc/nginx/snippets/fluxgate-site-headers.conf:ro" \
  -v "$CUT/nginx/fluxgate-retired.conf:/etc/nginx/snippets/fluxgate-retired.conf:ro" \
  -v "$CUT/nginx/fluxgate-sub2api-proxy.conf:/etc/nginx/snippets/fluxgate-sub2api-proxy.conf:ro" \
  -v "$CUT/nginx/fluxgate-sub2api-rootapi.conf:/etc/nginx/snippets/fluxgate-sub2api-rootapi.conf:ro" \
  -v "$CUT/nginx/fluxgate-no-cred-query.conf:/etc/nginx/snippets/fluxgate-no-cred-query.conf:ro" \
  -v "$le2:/etc/letsencrypt:ro" -v "$CW/www:/var/www/fluxgate:ro" "$NGINX_IMAGE")
sleep 2; ccport=$(docker port "$cc" 443/tcp | head -1 | sed 's/.*://')
ccrc=0; LOGIN_LIMIT_TEST=1 NGINX_LOGS_CMD="docker logs $cc" FORCE_502_PATH=/api/v1/fg-force-502 FIFO_PATH=/brand/fg-test-fifo sh "$ROOT/tools/deploy-check/compat-check.sh" https://fluxgate.tech -k --connect-to "fluxgate.tech:443:127.0.0.1:$ccport" || ccrc=1
curl -sk --max-time 20 --connect-to "fluxgate.tech:443:127.0.0.1:$ccport" https://fluxgate.tech/login | grep -qF '<link rel="stylesheet" href="/site/console-8/colors.css"><link rel="stylesheet" href="/site/console-8/style.css"><script src="/site/console-8/console.js"></script></head>' || { echo "/login: nginx did not add the stylesheet of the sign-in pages" >&2; ccrc=1; }
bash "$ROOT/tools/deploy-check/client-check.sh" https://fluxgate.tech 200 -k --connect-to "fluxgate.tech:443:127.0.0.1:$ccport" || ccrc=1
docker logs "$cc" 2>&1 | grep -q 'QA4-CANARY' && { echo "error log recorded a refused credential query" >&2; ccrc=1; }
# admin tunnel listener, from inside the container (it listens on the container's loopback only)
tunnel_check() { # container label -> sets ccrc=1 on failure
  for p in /login /admin/dashboard; do
    th=$(docker exec "$1" curl -s -D - -o /dev/null "http://127.0.0.1:18092$p" | tr -d '\r')
    tn=$(printf '%s\n' "$th" | grep -ci '^content-security-policy:' || true)
    printf '%s\n' "$th" | grep -qi '^HTTP/1.1 200' && printf '%s\n' "$th" | grep -qxF "Content-Security-Policy: $(printf '%s' "$csp2_tunnel" | sed -E 's/^add_header Content-Security-Policy "(.*)" always;$/\1/')" \
      || { echo "admin tunnel ($2) $p: 200 with the tunnel CSP expected" >&2; ccrc=1; }
    printf '%s\n' "$th" | grep -i '^content-security-policy:' | grep -v nonce- | grep -qi airwallex && { echo "admin tunnel ($2) $p: airwallex in nginx's CSP" >&2; ccrc=1; }
    [ "$p" != /login ] || [ "$tn" = 2 ] || { echo "admin tunnel ($2) /login: $tn CSP headers (want nginx's and sub2api's nonce CSP)" >&2; ccrc=1; }
  done
  s=$(docker exec "$1" curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:18092/api/v1/admin/users?token=QA4-CANARY-T")
  [ "$s" = 400 ] || { echo "admin tunnel ($2): credential in the query string answered $s, want 400" >&2; ccrc=1; }
  if [ "$ccrc" = 0 ]; then echo "ok   admin tunnel 127.0.0.1:18092 ($2): second CSP on /login and /admin/dashboard next to the nonce CSP; credential query 400"; fi
}
tunnel_check "$cc" "after the switch, next to fluxgate-sub2api.conf"
docker rm -f "$cc" >/dev/null
# Before the switch (PLAN section 18 steps 1-6): only conf.d/fluxgate-limits.conf, the credential snippet
# and the tunnel site are new; the live site stays enabled. The stand-in has the live site's own
# "map $http_upgrade $connection_upgrade" (read-only nginx -T, 2026-12-22), so a clash would fail here.
cat > "$CW/stub/live-site.conf" <<'LIVE'
map $http_upgrade $connection_upgrade {
    default upgrade;
    '' close;
}
server {
    listen 80 default_server;
    location / { proxy_set_header Connection $connection_upgrade; return 200 "live site stand-in"; }
}
LIVE
pc=$(docker run -d \
  -v "$CW/stub/zz-stub-upstream.conf:/etc/nginx/conf.d/zz-stub-upstream.conf:ro" \
  -v "$CW/stub/live-site.conf:/etc/nginx/conf.d/default.conf:ro" \
  -v "$CUT/nginx/fluxgate-limits.conf:/etc/nginx/conf.d/00-fluxgate-limits.conf:ro" \
  -v "$CUT/nginx/fluxgate-admin-tunnel.conf:/etc/nginx/conf.d/fluxgate-admin-tunnel.conf:ro" \
  -v "$CUT/nginx/fluxgate-no-cred-query.conf:/etc/nginx/snippets/fluxgate-no-cred-query.conf:ro" "$NGINX_IMAGE")
sleep 2
docker exec "$pc" nginx -t >/dev/null 2>&1 || { echo "admin tunnel before the switch: nginx -t failed" >&2; docker logs "$pc" 2>&1 | tail -5 >&2; ccrc=1; }
tunnel_check "$pc" "before the switch, next to the live site"
docker rm -f "$pc" >/dev/null
[ "$ccrc" = 0 ] || { echo "compat checks failed" >&2; exit 1; }

echo "deploy config OK"
