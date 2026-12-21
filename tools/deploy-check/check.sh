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
# artifacts.sha256 is current (preflight re-checks it on the host).
(cd "$CUT" && sha256sum -c --quiet artifacts.sha256) || bad "deploy/sub2api-cutover/artifacts.sha256 is stale (regenerate: see README ¡ì1)"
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
      -v "$le2:/etc/letsencrypt:ro" \
      "$NGINX_IMAGE" nginx -t -q
  done
done

echo "deploy config OK"
