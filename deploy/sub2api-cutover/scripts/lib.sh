# Shared settings for the cutover scripts. Every value can be overridden from
# the environment, which is how the isolated drill (REHEARSAL.md) runs the same
# scripts against its own containers, ports and nginx prefix.
#
# Three parties (security checklist §10):
#   N-old  new-api: users, keys, balance ledger. Sole writer until handover.
#   S-old  existing sub2api: upstream account pool + admin host. Kept as is.
#   T      new isolated sub2api instance with its own database (target/).
: "${SUDO=sudo -n}"
: "${DOCKER:=$SUDO docker}"
: "${NGINX_AVAIL:=/etc/nginx/sites-available}"
: "${NGINX_ENABLED:=/etc/nginx/sites-enabled}"
: "${NGINX_TEST:=$SUDO nginx -t -q}"
: "${NGINX_RELOAD:=$SUDO systemctl reload nginx}"
: "${NGINX_DUMP:=$SUDO nginx -T}"
: "${SITE_URL:=https://fluxgate.tech}"
: "${CURL_RESOLVE:=--resolve fluxgate.tech:443:127.0.0.1}"
# N-old
: "${NEWAPI_CTR:=new-api}"
: "${NEWAPI_PG:=postgres}"
: "${NEWAPI_DB_USER:=root}"
: "${NEWAPI_DB:=new-api}"
: "${NEWAPI_PORT:=3000}"
: "${NEWAPI_NET:=new-api_default}"   # docker network of N-old's database
# S-old
: "${SOLD_CTR:=sub2api}"
: "${SOLD_PG:=sub2api-postgres}"
: "${SOLD_REDIS:=sub2api-redis}"
: "${SOLD_DB_USER:=sub2api}"
: "${SOLD_DB:=sub2api}"
: "${SOLD_ENV:=/home/ubuntu/sub2api/.env}"
# T (target/docker-compose.yml; project and port are fixed there, not here)
: "${T_PROJECT:=fluxgate-sub2api-t}"
: "${T_CTR:=sub2api-t}"
: "${T_PG:=sub2api-t-postgres}"
: "${T_REDIS:=sub2api-t-redis}"
: "${T_DB_USER:=sub2api}"
: "${T_DB:=sub2api}"
: "${T_PORT:=18090}"
: "${T_ENV:=/home/ubuntu/sub2api-t/.env}"
: "${T_NET:=fluxgate-sub2api-t-net}"
: "${BATCH_INTERVAL:=5}"
: "${STATE_DIR:=/home/ubuntu/staging/sub2api-cutover/state}"
: "${RELEASE_LOCK:=/home/ubuntu/staging/fluxgate-new-api-release.lock}"
: "${SQL_DIR:=$(cd "$(dirname "${BASH_SOURCE[0]}")/../sql" && pwd)}"

log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" | tee -a "$STATE_DIR/release.log" >&2; }
die() { log "FATAL: $*"; exit 1; }
take_lock() { exec 8>"$RELEASE_LOCK"; flock -n 8 || die "release lock is held: $RELEASE_LOCK"; }
_psql() { local ctr=$1 user=$2 db=$3; shift 3; $DOCKER exec -i "$ctr" psql -U "$user" -d "$db" -At -F '|' -v ON_ERROR_STOP=1 "$@"; }
newapi_sql() { _psql "$NEWAPI_PG" "$NEWAPI_DB_USER" "$NEWAPI_DB" "$@"; }
sold_sql() { _psql "$SOLD_PG" "$SOLD_DB_USER" "$SOLD_DB" "$@"; }
t_sql() { _psql "$T_PG" "$T_DB_USER" "$T_DB" "$@"; }
mode_of_site() { curl -sS -o /dev/null -D - --max-time 15 $CURL_RESOLVE "$SITE_URL/__fluxgate_mode_probe" 2>/dev/null | tr -d '\r' | awk -F': ' 'tolower($1)=="x-fluxgate-mode"{print $2}'; }
# nginx reload is asynchronous: old workers keep answering for a moment. Poll
# (new connection each time) until the expected mode is served 5 times in a
# row (an old worker may still answer once), max ~20 s.
wait_mode() { local i ok=0; for i in $(seq 1 40); do if [ "$(mode_of_site)" = "$1" ]; then ok=$((ok+1)); [ $ok -ge 5 ] && return 0; else ok=0; fi; sleep 0.5; done; return 1; }
# Leaving a mode (e.g. back to the pre-cutover site, which sends no mode header):
# one good probe can hit a new worker while an old one still answers, so require
# 5 consecutive probes without the mode (max ~20 s).
wait_not_mode() { local i ok=0; for i in $(seq 1 40); do if [ "$(mode_of_site)" != "$1" ]; then ok=$((ok+1)); [ $ok -ge 5 ] && return 0; else ok=0; fi; sleep 0.5; done; return 1; }
running() { [ "$($DOCKER inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ]; }
seal_ctr() { # stop a container and keep it stopped across reboots (kept, not removed)
  $DOCKER update --restart=no "$1" >/dev/null
  running "$1" && $DOCKER stop -t 30 "$1" >/dev/null
  test "$($DOCKER inspect -f '{{.State.Running}} {{.HostConfig.RestartPolicy.Name}}' "$1")" = "false no" || die "$1 not sealed"
}
unseal_ctr() { $DOCKER update --restart="${2:-unless-stopped}" "$1" >/dev/null; $DOCKER start "$1" >/dev/null; }

# ---- write-authority handover (security G5/G6) ------------------------------
# One persisted state, advanced only forward along
#   old_writable -> old_frozen -> new_writable          (handover)
#   new_writable -> new_frozen -> old_writable          (rollback)
#   old_frozen   -> old_writable                        (abort before opening)
# Transitions are atomic (rename) under the release lock. The handover record
# is created once, at the first old_writable -> old_frozen, and never rewritten.
HSTATE="$STATE_DIR/handover.state"
HRECORD="$STATE_DIR/handover.record"
# A missing state file means "no handover ever ran here" only if nothing else of a
# handover is there either; otherwise it is "missing" and every caller refuses
# (security L3: never fail open to old_writable).
handover_traces() { ls "$STATE_DIR"/handover.record* "$STATE_DIR"/phase.*.done "$STATE_DIR"/t-open-watermark.txt >/dev/null 2>&1 || ls -d "$STATE_DIR"/archive.* >/dev/null 2>&1; }
hstate() { if [ -e "$HSTATE" ]; then cat "$HSTATE"; elif handover_traces; then echo missing; else echo old_writable; fi; }
state_sane() {
  case "$(hstate)" in
    old_writable|old_frozen|new_writable|new_frozen) return 0 ;;
    missing) log "L3: $HSTATE is missing but handover records, markers or watermarks exist in $STATE_DIR"; return 1 ;;
    *) log "L3: invalid handover state '$(hstate)' in $HSTATE"; return 1 ;;
  esac
}
advance() { # from to
  local cur; cur=$(hstate)
  [ "$cur" = "$1" ] || die "handover state is $cur, expected $1 (refusing $1 -> $2)"
  case "$1>$2" in
    'old_writable>old_frozen'|'old_frozen>new_writable'|'new_writable>new_frozen'|'new_frozen>old_writable'|'old_frozen>old_writable') ;;
    *) die "illegal handover transition $1 -> $2" ;;
  esac
  printf '%s\n' "$2" > "$HSTATE.tmp" && mv -f "$HSTATE.tmp" "$HSTATE"
  if [ "$2" = old_frozen ] && [ ! -e "$HRECORD" ]; then
    printf 'handover_id=%s\nstarted_at=%s\noperator=%s\n' "$(date -u +%Y%m%dT%H%M%SZ)-$$" "$(date -u +%FT%TZ)" "${SUDO_USER:-$(id -un)}" > "$HRECORD"
  fi
  [ "$2" = new_writable ] && printf 'new_writable_at=%s\n' "$(date -u +%FT%TZ)" >> "$HRECORD"
  log "handover state $1 -> $2 ($(grep '^handover_id=' "$HRECORD" 2>/dev/null | cut -d= -f2))"
}

# ---- T isolation before the public switch (security G4) ---------------------
# T must not be reachable from outside and must not have served any external
# client: published ports loopback only, DB/Redis unpublished, not on the
# new-api network, no nginx site referring to T's port, and T's own access log
# shows no client outside loopback / docker networks.
t_isolated() {
  local p bad=0
  p=$($DOCKER port "$T_CTR" 2>/dev/null || true)
  [ -n "$p" ] || { log "G4: $T_CTR publishes no port"; bad=1; }
  printf '%s\n' "$p" | grep . | grep -vqE -- "-> 127\.0\.0\.1:$T_PORT$" && { log "G4: $T_CTR publishes a non-loopback port: $(echo $p)"; bad=1; }
  for c in "$T_PG" "$T_REDIS"; do [ -z "$($DOCKER port "$c" 2>/dev/null)" ] || { log "G4: $c publishes a port"; bad=1; }; done
  $DOCKER inspect -f '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}' "$T_CTR" | grep -qw new-api_default && { log "G4: $T_CTR is on new-api_default"; bad=1; }
  ss -ltnH 2>/dev/null | awk '{print $4}' | grep -E ":$T_PORT$" | grep -vqE "^127\.0\.0\.1:$T_PORT$" && { log "G4: port $T_PORT listens beyond loopback"; bad=1; }
  if [ "${1:-}" != after-open ]; then
    $NGINX_DUMP 2>/dev/null | grep -vE '^\s*#' | grep -qE "127\.0\.0\.1:$T_PORT|localhost:$T_PORT" && { log "G4: an enabled nginx site points to T ($T_PORT)"; bad=1; }
    local ext; ext=$($DOCKER logs "$T_CTR" 2>&1 | grep -F '"http.access"' | sed -nE 's/.*"client_ip": "([^"]*)".*/\1/p' \
      | grep -vcE '^(127\.|::1$|10\.|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.)' || true)
    [ "${ext:-0}" = 0 ] || { log "G4: T served $ext requests from non-local clients"; bad=1; }
  fi
  [ $bad = 0 ] && log "G4: T isolated ($(echo $p))"
  return $bad
}

# No balance or billing state may live only in Redis at freeze (security, item 2).
# sub2api keeps in-flight reservations only in Redis (repository/billing_inflight_cache.go:
# billing:inflight*) and in-flight slots in concurrency:account|user
# (repository/concurrency_cache.go). After the drain both must be empty.
# billing:balance / billing:sub are read caches of the DB and are not counted.
redis_inflight_keys() { # container envfile -> count of in-flight reservation and slot keys
  local pw; pw=$($SUDO grep -E '^(REDIS_PASSWORD|T_REDIS_PASSWORD)=' "$2" | head -1 | cut -d= -f2-)
  $DOCKER exec -e REDISCLI_AUTH="$pw" "$1" redis-cli --scan --count 1000 </dev/null \
    | grep -cE '^(billing:inflight|concurrency:(account|user))' || true
}
mkdir -p "$STATE_DIR"
