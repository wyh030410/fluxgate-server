#!/usr/bin/env bash
# Prepare the isolated drill on a disposable Docker host (WSL2 distro on F:).
# Usage: bash setup.sh <repo-root> <site-artifact-web-dir>
set -Eeuo pipefail
repo=${1:?repo}; web=${2:?web dir}
D=/root/drill
here="$repo/deploy/sub2api-cutover"
mkdir -p "$D"/{state,www,www-html,nginx/{logs,conf.d,snippets,sites-available,sites-enabled}}
umask 077
if [ ! -f "$D/.env" ]; then
  r() { head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n'; }
  { echo "PG_PASSWORD=$(r)"; echo "REDIS_PASSWORD=$(r)"; echo "SESSION_SECRET=$(r)"
    echo "S2_PG_PASSWORD=$(r)"; echo "S2_REDIS_PASSWORD=$(r)"; echo "S2_ADMIN_PASSWORD=Drill-$(r | cut -c1-20)"
    echo "S2_JWT_SECRET=$(r)"; echo "S2_TOTP_KEY=$(r)"; } > "$D/.env"
fi
umask 022
# static site = the locked PR #30 artifact, plus a 1-byte stand-in installer
cp -r "$web"/. "$D/www/"; mkdir -p "$D/www/download"; printf 'x' > "$D/www/download/Fluxgate-Setup-latest-x64.exe"
# nginx: production files rendered for loopback ports and drill paths
render() {
  sed -E -e '/ssl_certificate|ssl_dhparam|options-ssl-nginx|listen \[::\]/d' \
      -e 's#listen 443 ssl;#listen 127.0.0.1:14210;#' \
      -e 's#listen 80;#listen 127.0.0.1:14218;#' \
      -e 's#127\.0\.0\.1:8080#127.0.0.1:14212#g; s#127\.0\.0\.1:3000#127.0.0.1:14211#g' \
      -e "s#/var/www/fluxgate#$D/www#g; s#/var/www/html#$D/www-html#g; s#/var/log/nginx/#$D/nginx/logs/#g" \
      -e 's#include snippets/#include snippets/#g' "$1" | tr -d '\r'
}
render "$here/drill/pre-cutover/fluxgate"                 > "$D/nginx/sites-available/fluxgate.pre-cutover"
render "$repo/deploy/nginx/fluxgate-public.conf"          > "$D/nginx/snippets/fluxgate-public.conf"
render "$here/nginx/pool.live.conf"                       > "$D/nginx/sites-available/pool.pre-cutover"
render "$here/nginx/fluxgate-maintenance.conf"            > "$D/nginx/sites-available/fluxgate.maintenance"
render "$here/nginx/fluxgate-sub2api.conf"                > "$D/nginx/sites-available/fluxgate.sub2api"
render "$here/nginx/pool.maintenance.conf"                > "$D/nginx/sites-available/pool.maintenance"
render "$here/nginx/pool.hardened.conf"                   > "$D/nginx/sites-available/pool.hardened"
for s in fluxgate-static fluxgate-retired fluxgate-sub2api-proxy; do render "$here/nginx/$s.conf" > "$D/nginx/snippets/$s.conf"; done
render "$here/nginx/fluxgate-limits.conf"                 > "$D/nginx/conf.d/fluxgate-limits.conf"
cat > "$D/nginx/nginx.conf" <<NGX
worker_processes 1;
pid $D/nginx/nginx.pid;
error_log $D/nginx/logs/error.log;
events { worker_connections 256; }
http {
    include /etc/nginx/mime.types;
    default_type application/octet-stream;
    access_log $D/nginx/logs/access.log;
    client_body_temp_path $D/nginx/tmp-body; proxy_temp_path $D/nginx/tmp-proxy;
    fastcgi_temp_path $D/nginx/tmp-fcgi; uwsgi_temp_path $D/nginx/tmp-uwsgi; scgi_temp_path $D/nginx/tmp-scgi;
    include conf.d/*.conf;
    include sites-enabled/*;
}
NGX
ln -sfn "$D/nginx/sites-available/fluxgate.pre-cutover" "$D/nginx/sites-enabled/fluxgate"
ln -sfn "$D/nginx/sites-available/pool.pre-cutover" "$D/nginx/sites-enabled/pool"
chmod 711 /root "$D"; chmod -R a+rX "$D/www" "$D/www-html"
echo "drill prepared in $D"
