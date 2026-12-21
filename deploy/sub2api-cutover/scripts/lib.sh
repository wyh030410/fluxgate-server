# Shared settings for the cutover scripts. Every value can be overridden from
# the environment, which is how the isolated drill (REHEARSAL.md) runs the same
# scripts against its own containers, ports and nginx prefix.
: "${SUDO=sudo -n}"
: "${DOCKER:=$SUDO docker}"
: "${NGINX_AVAIL:=/etc/nginx/sites-available}"
: "${NGINX_ENABLED:=/etc/nginx/sites-enabled}"
: "${NGINX_TEST:=$SUDO nginx -t -q}"
: "${NGINX_RELOAD:=$SUDO systemctl reload nginx}"
: "${SITE_URL:=https://fluxgate.tech}"
: "${CURL_RESOLVE:=--resolve fluxgate.tech:443:127.0.0.1}"
: "${NEWAPI_CTR:=new-api}"
: "${NEWAPI_PG:=postgres}"
: "${NEWAPI_DB_USER:=root}"
: "${NEWAPI_DB:=new-api}"
: "${NEWAPI_PORT:=3000}"
: "${SUB2API_CTR:=sub2api}"
: "${SUB2API_PG:=sub2api-postgres}"
: "${SUB2API_DB_USER:=sub2api}"
: "${SUB2API_DB:=sub2api}"
: "${SUB2API_ENV:=/home/ubuntu/sub2api/.env}"
: "${BATCH_INTERVAL:=5}"
: "${STATE_DIR:=/home/ubuntu/staging/sub2api-cutover/state}"
: "${RELEASE_LOCK:=/home/ubuntu/staging/fluxgate-new-api-release.lock}"
: "${SQL_DIR:=$(cd "$(dirname "${BASH_SOURCE[0]}")/../sql" && pwd)}"

log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" | tee -a "$STATE_DIR/release.log" >&2; }
die() { log "FATAL: $*"; exit 1; }
take_lock() { exec 8>"$RELEASE_LOCK"; flock -n 8 || die "release lock is held: $RELEASE_LOCK"; }
newapi_sql() { $DOCKER exec -i "$NEWAPI_PG" psql -U "$NEWAPI_DB_USER" -d "$NEWAPI_DB" -At -F '|' -v ON_ERROR_STOP=1 "$@"; }
sub2api_sql() { $DOCKER exec -i "$SUB2API_PG" psql -U "$SUB2API_DB_USER" -d "$SUB2API_DB" -At -F '|' -v ON_ERROR_STOP=1 "$@"; }
mode_of_site() { curl -sS -o /dev/null -D - --max-time 15 $CURL_RESOLVE "$SITE_URL/__fluxgate_mode_probe" 2>/dev/null | tr -d '\r' | awk -F': ' 'tolower($1)=="x-fluxgate-mode"{print $2}'; }
# nginx reload is asynchronous: old workers keep answering for a moment. Poll
# (new connection each time) until the expected mode is served, max ~15 s.
wait_mode() { local i; for i in $(seq 1 30); do [ "$(mode_of_site)" = "$1" ] && return 0; sleep 0.5; done; return 1; }
mkdir -p "$STATE_DIR"
