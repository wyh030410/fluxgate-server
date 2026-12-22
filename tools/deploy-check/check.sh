#!/bin/sh
# Validates deploy/ without touching a server:
#   1. `docker compose config -q` for both Compose projects, with dummy secrets
#   2. `nginx -t` on deploy/nginx/* inside the official nginx image, with a
#      throwaway self-signed certificate at the Let's Encrypt paths.
# Needs Docker. Run from anywhere: sh tools/deploy-check/check.sh
set -eu

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
# R1c: pinned by digest (nginx:1.27-alpine as pulled 2026-12-21); override with NGINX_IMAGE.
NGINX_IMAGE=${NGINX_IMAGE:-nginx:1.27-alpine@sha256:65645c7bb6a0661892a8b03b89d0743208a18dd2f3f17a54ef4b76fb8e2f2a10}
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

echo "== compose: deploy/new-api"
(cd "$ROOT/deploy/new-api" && \
  PG_PASSWORD=x REDIS_PASSWORD=x SESSION_SECRET=x \
  docker compose --env-file /dev/null -f docker-compose.yml config -q)

echo "== compose: deploy/sub2api (base + override)"
(cd "$ROOT/deploy/sub2api" && \
  POSTGRES_PASSWORD=x \
  docker compose --env-file /dev/null -f docker-compose.yml -f docker-compose.override.yml config -q)

echo "== compose: deploy/sub2api fails without POSTGRES_PASSWORD"
if (cd "$ROOT/deploy/sub2api" && env -u POSTGRES_PASSWORD \
  docker compose --env-file /dev/null -f docker-compose.yml -f docker-compose.override.yml config -q) 2>/dev/null; then
  echo "expected a missing POSTGRES_PASSWORD to fail" >&2
  exit 1
fi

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
for f in "$CUT/nginx/fluxgate-sub2api.conf" "$CUT/nginx/fluxgate-maintenance.conf" "$CUT/nginx/pool.hardened.conf" "$CUT/nginx/pool.maintenance.conf"; do
  grep -Eq '^[[:space:]]*access_log[^;]*fg_noquery' "$f" || bad "$f: access_log without fg_noquery"
  grep -E '^[[:space:]]*access_log' "$f" | grep -vqE 'fg_noquery|off;' && bad "$f: an access_log not using fg_noquery"
done
# Rate limits on login and admin on both hosts.
for f in "$CUT/nginx/fluxgate-sub2api.conf" "$CUT/nginx/pool.hardened.conf"; do
  grep -Eq 'limit_req zone=fg_auth' "$f" || bad "$f: no limit_req on auth"
  grep -Eq 'limit_req zone=fg_admin' "$f" || bad "$f: no limit_req on admin"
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
grep -Eq '^[^#]*rewrite \^ /\? break;' "$PH" || bad "pool.hardened: SPA routes must reach T as / only (an active rewrite, R1)"
spa=$(sed -n 's/^[[:space:]]*location ~ ^\/(\([a-z|-]*\))(\/|\$) {$/\1/p' "$PH")
test -n "$spa" || bad "pool.hardened: SPA route allow-list not found"
for seg in $(grep -hoE "path: '/[a-z][a-z0-9-]*" "$ROOT"/src/sub2api/frontend/src/router/*.ts | sed "s#path: '/##" | sort -u); do
  [ "$seg" = setup ] && continue
  printf '%s\n' "$spa" | tr '|' '\n' | grep -qx "$seg" || bad "pool.hardened: SPA route /$seg is not allow-listed (recheck ROUTES.md §5)"
  printf '/%s\n' "$seg" | grep -Eq "$rx" && bad "SPA route /$seg collides with the closed root model API"
done
# N1: fluxgate.tech is an allow-list too: SPA routes as on the admin host, a 404
# catch-all, and on both sites only reviewed locations reach T.
FS="$CUT/nginx/fluxgate-sub2api.conf"
grep -Eq '^[[:space:]]*location / \{ default_type application/json; return 404' "$FS" || bad "fluxgate.sub2api: catch-all location / must return 404 (allow-list, N1)"
spa2=$(sed -n 's/^[[:space:]]*location ~ ^\/(\([a-z|-]*\))(\/|\$) {$/\1/p' "$FS")
test -n "$spa2" || bad "fluxgate.sub2api: SPA route allow-list not found"
[ "$spa2" = "$spa" ] || bad "fluxgate.sub2api and pool.hardened SPA allow-lists differ"
grep -Eq '^[^#]*rewrite \^ /\? break;' "$FS" || bad "fluxgate.sub2api: SPA routes must reach T as / only (an active rewrite, R1)"
# R1b: these checks read statements (nginx-scope.awk MODE=stmts: the nginx tokenizer
# rules, comments stripped, a directive split across lines joined), not lines.
stm() { awk -v MODE=stmts -f "$ROOT/tools/deploy-check/nginx-scope.awk" "$1"; }
proxied() { stm "$1" | awk '/ \{$/ { d++; H[d] = substr($0, 1, length($0) - 2); next }
    $0 == "}" { d--; next }
    /^include ["\047]?snippets\/fluxgate-sub2api-proxy\.conf["\047]?;$/ {
      for (k = d; k > 0; k--) if (H[k] ~ /^location /) { print H[k]; break }
      if (k == 0) print "(outside any location)" }' | sort -u; }
proxied_bad() { # file kind(FS|PH) -> BAD lines
  proxied "$1" | while IFS= read -r loc; do
    case "$loc" in
      'location = /'|'location = /health'|'location = /setup/status'|'location ^~ /assets/'|'location ^~ /api/v1/'|'location ^~ /api/v1/auth/'|'location ^~ /api/v1/admin/') ;;
      'location ~ ^/[A-Za-z0-9_-]+\.(svg|ico|png|webp|txt|webmanifest)$') ;;
      'location ^~ /v1/'|'location ^~ /v1beta/') [ "$2" = FS ] || echo "BAD $1: $loc proxies the model API" ;;
      "location ~ ^/($spa)(/|\$)") ;;
      *) echo "BAD $1: $loc reaches T but is not in the reviewed list (N1)" ;;
    esac
  done
}
{ proxied_bad "$FS" FS; proxied_bad "$PH" PH; } > "$WORK/proxied.bad" 2>&1
[ -s "$WORK/proxied.bad" ] && bad "$(tr '\n' ';' < "$WORK/proxied.bad")"
# R1 (security, PR #45): T is reached only through the reviewed proxy snippet. With
# comments stripped, the two sites and the snippets they include have no direct
# proxy_pass, no 18090, no error_page (error_page 404 = @t would hand every unknown
# path to a named location) and no named location; and they include only reviewed files.
r1_bad() {
  stm "$1" | grep -E 'proxy_pass|18090|error_page|^location ?@' | sed "s#^#BAD $1: #; s#\$# (R1)#"
  stm "$1" | sed -n -E 's/^include( (.*))?;$/\2/p' | tr -d "\"'" | sort -u | while IFS= read -r inc; do
    case "$inc" in
      snippets/fluxgate-sub2api-proxy.conf|snippets/fluxgate-static.conf|snippets/fluxgate-retired.conf|snippets/fluxgate-sub2api-rootapi.conf|snippets/fluxgate-admin-allow.conf|/etc/letsencrypt/options-ssl-nginx.conf) ;;
      *) echo "BAD $1: include $inc is not a reviewed snippet (R1)" ;;
    esac
  done
}
for f in "$FS" "$PH" "$CUT/nginx/fluxgate-static.conf" "$CUT/nginx/fluxgate-retired.conf" "$CUT/nginx/fluxgate-sub2api-rootapi.conf" "$CUT/nginx/fluxgate-admin-allow.conf.example"; do
  r1_bad "$f"
done > "$WORK/r1.bad" 2>&1
[ -s "$WORK/r1.bad" ] && bad "$(tr '\n' ';' < "$WORK/r1.bad")"
# N1: route literals in the whole server package (any file, any receiver) against
# the reviewed inventory, and a mutation test that the inventory check catches
# r.Handle, a new file, a renamed receiver and a new prefix.
SRV="$ROOT/src/sub2api/backend/internal/server"
INV="$ROOT/tools/deploy-check/sub2api-route-segments.txt"
sh "$ROOT/tools/deploy-check/route-inventory.sh" "$SRV" "$INV" || bad "sub2api route inventory changed (route-inventory.sh)"
TMPDIR="$WORK" sh "$ROOT/tools/deploy-check/route-mutation-test.sh" "$SRV" "$INV" > "$WORK/mutation.out" 2>&1 || bad "route inventory mutation test: $(tr '\n' ';' < "$WORK/mutation.out")"
# L6: sub2api sends the nonce CSP itself; nginx adds none on the sub2api sites,
# and the URL table asserts the header on both hosts.
grep -Eqi '^[^#]*add_header[[:space:]]+Content-Security-Policy' "$CUT/nginx/fluxgate-sub2api.conf" "$PH" && bad "nginx adds a CSP on a sub2api site"
[ "$(grep -c 'hdr:^content-security-policy:.*nonce-' "$ROOT/tools/deploy-check/cutover-urls.tsv")" -ge 2 ] || bad "cutover-urls.tsv: CSP header rows missing for both hosts"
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
# Security info (d857e52): the drill kill hook is inert in production. Every use of
# CUTOVER_DRILL_KILL_AT in the shipped scripts sits on a line that also requires the
# drill marker file, every "kill -KILL" is on such a line, and no marker is committed.
for l in $(grep -n 'CUTOVER_DRILL_KILL_AT\|kill -KILL' "$CUT"/scripts/*.sh | grep -v ':[0-9]*:[[:space:]]*#' | cut -d: -f1,2); do
  sed -n "${l#*:}p" "${l%%:*}" | grep -q '\[ -f "$STATE_DIR/\.drill-kill-at" \]' || bad "${l##*/}: drill kill hook without the marker-file guard"
done
[ "$(grep -l 'CUTOVER_DRILL_KILL_AT' "$CUT"/scripts/*.sh | wc -l)" -le 1 ] || bad "drill kill hook in more than one shipped script"
(cd "$ROOT" && git ls-files 2>/dev/null | grep -q 'drill-kill-at$') && bad "a drill kill marker file is committed"
# QA N2 / coco: rollback.sh keeps no raw tool or verifier output on disk (no private
# temporary files at all; raw output is classified through a pipe).
grep -v '^[[:space:]]*#' "$CUT/scripts/rollback.sh" | grep -nE 'mktemp|\.raw\b|RAW_DIR' && bad "rollback.sh writes raw tool output to a file (QA N2)"
# Security info (d857e52): Redis passwords are passed to docker exec by name only.
grep -nE 'REDISCLI_AUTH=' "$CUT"/scripts/*.sh "$CUT"/drill/*.sh | grep -v ':[0-9]*:[[:space:]]*#' | grep -E -- '-e[[:space:]]+REDISCLI_AUTH=' && bad "REDISCLI_AUTH value in a docker exec argument list"
# Security info (d857e52): committed drill evidence carries no host address or host
# path (WSL / docker bridge IPs, /mnt/<drive>/ or Windows user paths); the export masks
# them (<drill-ip>, <repo>, <drill-tmp>).
grep -rnE '\b(172\.(1[6-9]|2[0-9]|3[01])|192\.168)\.[0-9]{1,3}\.[0-9]{1,3}\b|/mnt/[a-z]/|[A-Za-z]:[\\/]Users[\\/]|/home/[a-z]' "$CUT/drill/evidence" | cut -c1-160 | grep . && bad "drill evidence holds a host address or host path"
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
      -v "$CUT/nginx/fluxgate-static.conf:/etc/nginx/snippets/fluxgate-static.conf:ro" \
      -v "$CUT/nginx/fluxgate-retired.conf:/etc/nginx/snippets/fluxgate-retired.conf:ro" \
      -v "$CUT/nginx/fluxgate-sub2api-proxy.conf:/etc/nginx/snippets/fluxgate-sub2api-proxy.conf:ro" \
      -v "$CUT/nginx/fluxgate-sub2api-rootapi.conf:/etc/nginx/snippets/fluxgate-sub2api-rootapi.conf:ro" \
      -v "$le2:/etc/letsencrypt:ro" \
      "$NGINX_IMAGE" nginx -t -q
  done
done
echo "-- pool.hardened.conf with the operator allow-list enabled"
sed 's|# include snippets/fluxgate-admin-allow.conf;|include snippets/fluxgate-admin-allow.conf;|' "$CUT/nginx/pool.hardened.conf" > "$WORK/pool.allow.conf"
grep -q '^ *include snippets/fluxgate-admin-allow.conf;' "$WORK/pool.allow.conf" || { echo "allow-list include not found in pool.hardened.conf" >&2; exit 1; }
docker run --rm \
  -v "$CUT/nginx/fluxgate-limits.conf:/etc/nginx/conf.d/00-fluxgate-limits.conf:ro" \
  -v "$WORK/pool.allow.conf:/etc/nginx/conf.d/pool.conf:ro" \
  -v "$CUT/nginx/fluxgate-sub2api.conf:/etc/nginx/conf.d/fluxgate.conf:ro" \
  -v "$CUT/nginx/fluxgate-static.conf:/etc/nginx/snippets/fluxgate-static.conf:ro" \
  -v "$CUT/nginx/fluxgate-retired.conf:/etc/nginx/snippets/fluxgate-retired.conf:ro" \
  -v "$CUT/nginx/fluxgate-sub2api-proxy.conf:/etc/nginx/snippets/fluxgate-sub2api-proxy.conf:ro" \
  -v "$CUT/nginx/fluxgate-sub2api-rootapi.conf:/etc/nginx/snippets/fluxgate-sub2api-rootapi.conf:ro" \
  -v "$CUT/nginx/fluxgate-admin-allow.conf.example:/etc/nginx/snippets/fluxgate-admin-allow.conf:ro" \
  -v "$le2:/etc/letsencrypt:ro" \
  "$NGINX_IMAGE" nginx -t -q

echo "== effective forwarding scope (nginx -T, R1)"
# The rendered configuration, includes expanded from the dump: every *_pass,
# rewrite, error_page and named location of the two post-open sites, by server and
# block, must equal the reviewed list exactly (cutover-proxy-scope.txt). Run for the
# sites as shipped and with the operator allow-list enabled.
render_scope() { # site pool -> sorted scope on stdout; RENDER-FAILED if nginx -T fails
  docker run --rm \
    -v "$CUT/nginx/fluxgate-limits.conf:/etc/nginx/conf.d/00-fluxgate-limits.conf:ro" \
    -v "$1:/etc/nginx/conf.d/fluxgate.conf:ro" \
    -v "$2:/etc/nginx/conf.d/pool.conf:ro" \
    -v "$CUT/nginx/fluxgate-static.conf:/etc/nginx/snippets/fluxgate-static.conf:ro" \
    -v "$CUT/nginx/fluxgate-retired.conf:/etc/nginx/snippets/fluxgate-retired.conf:ro" \
    -v "$CUT/nginx/fluxgate-sub2api-proxy.conf:/etc/nginx/snippets/fluxgate-sub2api-proxy.conf:ro" \
    -v "$CUT/nginx/fluxgate-sub2api-rootapi.conf:/etc/nginx/snippets/fluxgate-sub2api-rootapi.conf:ro" \
    -v "$CUT/nginx/fluxgate-admin-allow.conf.example:/etc/nginx/snippets/fluxgate-admin-allow.conf:ro" \
    -v "$le2:/etc/letsencrypt:ro" \
    "$NGINX_IMAGE" nginx -T -q > "$WORK/nginx-T.txt" 2>"$WORK/nginx-T.err" || { echo RENDER-FAILED; return 0; }
  awk -v ROOTS=/etc/nginx/conf.d/fluxgate.conf,/etc/nginx/conf.d/pool.conf -f "$ROOT/tools/deploy-check/nginx-scope.awk" "$WORK/nginx-T.txt" | sort
}
SCOPE="$ROOT/tools/deploy-check/cutover-proxy-scope.txt"
for pool in "$CUT/nginx/pool.hardened.conf" "$WORK/pool.allow.conf"; do
  render_scope "$CUT/nginx/fluxgate-sub2api.conf" "$pool" > "$WORK/scope.txt"
  if ! diff "$SCOPE" "$WORK/scope.txt" > "$WORK/scope.diff"; then
    echo "FAIL: effective forwarding scope differs from tools/deploy-check/cutover-proxy-scope.txt ($(basename "$pool")):" >&2
    sed 's/^/  /' "$WORK/scope.diff" "$WORK/nginx-T.err" >&2
    exit 1
  fi
  echo "-- $(basename "$pool"): $(wc -l < "$WORK/scope.txt") scope lines, all reviewed"
done
echo "== effective scope mutation test (R1): each mutant must change the rendered scope or fail to render"
catch='^    location / { default_type application/json; return 404'
# split-include (R1b): the include of the proxy snippet spread over four lines.
# hash-in-token (R1b): "a#b" is one token for nginx, not a comment, so the include
# after it is live. Both must also be caught by the static statement checks.
for m in direct-proxy errorpage-named commented-rewrite unreviewed-include split-include hash-in-token; do
  case $m in
    split-include)      sed "s#$catch#    location ^~ /files/ {\n        include\n            snippets/fluxgate-sub2api-proxy.conf\n        ;\n    }\n&#" "$FS" ;;
    hash-in-token)      sed "s#$catch#    location ^~ /files/ { set \$fg_x a\#b; include snippets/fluxgate-sub2api-proxy.conf; }\n&#" "$FS" ;;
    direct-proxy)       sed "s#$catch#    location ^~ /files/ { proxy_pass http://127.0.0.1:18090; }\n&#" "$FS" ;;
    errorpage-named)    sed "s#$catch#    error_page 404 = @t;\n    location @t { include snippets/fluxgate-sub2api-proxy.conf; }\n&#" "$FS" ;;
    commented-rewrite)  sed 's#^\([[:space:]]*\)rewrite ^ /? break;#\1\# rewrite ^ /? break;#' "$FS" ;;
    unreviewed-include) sed "s#$catch#    location ^~ /files/ { include snippets/fluxgate-other.conf; }\n&#" "$FS" ;;
  esac > "$WORK/mutant.conf"
  cmp -s "$FS" "$WORK/mutant.conf" && { echo "FAIL: mutant $m did not apply" >&2; exit 1; }
  render_scope "$WORK/mutant.conf" "$CUT/nginx/pool.hardened.conf" > "$WORK/mscope.txt"
  if cmp -s "$SCOPE" "$WORK/mscope.txt"; then echo "FAIL: mutant $m not caught by the effective scope check" >&2; exit 1; fi
  grep -q RENDER-FAILED "$WORK/mscope.txt" && case $m in split-include|hash-in-token) echo "FAIL: mutant $m must render (real nginx accepts it): $(head -3 "$WORK/nginx-T.err")" >&2; exit 1 ;; esac
  case $m in split-include|hash-in-token)
    proxied_bad "$WORK/mutant.conf" FS | grep -q 'location ^~ /files/' || { echo "FAIL: mutant $m not caught by the static proxied check" >&2; exit 1; } ;;
  esac
  echo "-- $m caught: $(diff "$SCOPE" "$WORK/mscope.txt" | grep -E '^[<>+-][^<>+-]' | head -1 | cut -c1-140)"
done
echo "deploy config OK"
