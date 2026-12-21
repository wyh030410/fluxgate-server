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
  POSTGRES_PASSWORD=x JWT_SECRET=x TOTP_ENCRYPTION_KEY=x \
  SECURITY_URL_ALLOWLIST_UPSTREAM_HOSTS=api.openai.com \
  docker compose --env-file /dev/null -f docker-compose.yml -f docker-compose.override.yml config -q)

for required in POSTGRES_PASSWORD JWT_SECRET TOTP_ENCRYPTION_KEY SECURITY_URL_ALLOWLIST_UPSTREAM_HOSTS; do
  echo "== compose: deploy/sub2api fails without $required"
  if (cd "$ROOT/deploy/sub2api" && \
    POSTGRES_PASSWORD=x JWT_SECRET=x TOTP_ENCRYPTION_KEY=x SECURITY_URL_ALLOWLIST_UPSTREAM_HOSTS=api.openai.com \
    env -u "$required" docker compose --env-file /dev/null -f docker-compose.yml -f docker-compose.override.yml config -q) 2>/dev/null; then
    echo "expected a missing $required to fail" >&2
    exit 1
  fi
done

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

echo "deploy config OK"
