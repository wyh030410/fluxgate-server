#!/usr/bin/env bash
# Atomically point sites-enabled/<site> at sites-available/<target>, test, reload.
# On a failed test the previous link is restored before anything is reloaded.
#   switch-site.sh fluxgate fluxgate.maintenance
set -Eeuo pipefail
. "$(dirname "$0")/lib.sh"
site=${1:?site}; target=${2:?target}
test -f "$NGINX_AVAIL/$target" || die "missing $NGINX_AVAIL/$target"
link="$NGINX_ENABLED/$site"
prev=$(readlink "$link")
$SUDO ln -sfn "$NGINX_AVAIL/$target" "$link.next"
$SUDO mv -Tf "$link.next" "$link"
if ! $NGINX_TEST; then
  $SUDO ln -sfn "$prev" "$link.next"; $SUDO mv -Tf "$link.next" "$link"
  die "nginx -t failed for $target; restored $prev (nothing reloaded)"
fi
$NGINX_RELOAD
log "site $site: $prev -> $NGINX_AVAIL/$target (reloaded)"
