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
# R2: files of a handover that are still in STATE_DIR outside an archive (the record,
# the state, the log and the archives are not counted)
handover_leftovers() { local f; for f in "$STATE_DIR"/*; do [ -e "$f" ] || continue
  case "${f##*/}" in handover.state|handover.state.tmp|handover.record*|release.log|archive.*) ;; *) echo "${f##*/}" ;; esac; done; }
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

# N-old's writer-state record (cutover_ro.handover_state_rec; the view handover_state
# and the interface's cutover_writer_handoff read it): release writes it at every
# transition with the CURRENT handover id (QA M4, coco/gateway (b)): old_frozen at
# drain, new_writable at open, new_frozen before the catch-up, released before N-old
# is reopened, archived when the handover is archived. It reads as new_frozen (the
# verifier's frozen, the writer's scope) only while release's catch-up session holds
# the advisory lock (QA N1, catchup_hold_begin). Skipped (logged) if the reverse
# interface is not installed on N-old; an older install without the record table
# gets the table it has.
nold_writer_state() { # state [handover id]
  local hid=${2:-} tbl
  [ -n "$hid" ] || hid=$(grep '^handover_id=' "$HRECORD" 2>/dev/null | cut -d= -f2)
  [ -n "$hid" ] || hid=none
  tbl=$(newapi_sql -c "select coalesce(to_regclass('cutover_ro.handover_state_rec')::text, to_regclass('cutover_ro.handover_state')::text, '')" </dev/null) || return 1
  if [ -z "$tbl" ]; then log "N-old writer state not recorded ($1): reverse interface not installed on N-old"; return 0; fi
  newapi_sql -q -c "insert into $tbl(source_instance, state, handover_id, at) values ('fluxgate-sub2api-t', '$1', '$hid', now())
                    on conflict (source_instance) do update set state = excluded.state, handover_id = excluded.handover_id, at = now()" </dev/null >/dev/null || return 1
  [ "$(newapi_sql -c "select state || '|' || handover_id from $tbl where source_instance = 'fluxgate-sub2api-t'" </dev/null)" = "$1|$hid" ] || return 1
  log "N-old writer state: $1 (handover $hid)"
}

# QA N1 / coco (PR #45 round 4): release's catch-up session on N-old. It holds the
# advisory lock (8095, 1) that cutover_ro.catchup_active() looks for, so the writer's
# scope and the verifier's frozen exist only while it lives. The session is a psql
# fed by a subshell that stops when catchup_hold_end asks or when this shell is gone
# (kill -0 every second): on SIGKILL of the release process its stdin closes, psql
# exits and the lock is released within about a second (drill N1). The subshell
# does not keep the release lock (fd 8) open.
CATCHUP_HOLDER=""; CATCHUP_STOP=""
catchup_active() { newapi_sql -c "select cutover_ro.catchup_active()" </dev/null 2>/dev/null; }
catchup_hold_begin() {
  local i a
  a=$(catchup_active) || return 1
  [ "$a" = f ] || { log "N1: another catch-up session already holds N-old's catch-up lock; not starting"; return 1; }
  CATCHUP_STOP="$STATE_DIR/.catchup-stop.$$"; rm -f "$CATCHUP_STOP"
  ( exec 8>&-; printf 'select pg_advisory_lock(8095, 1);\n'
    while kill -0 $$ 2>/dev/null && [ ! -e "$CATCHUP_STOP" ]; do sleep 1; done ) | newapi_sql -q >/dev/null 2>&1 8>&- &
  CATCHUP_HOLDER=$!
  for i in $(seq 1 40); do [ "$(catchup_active)" = t ] && { log "N1: catch-up session open on N-old"; return 0; }; sleep 0.5; done
  catchup_hold_end; return 1
}
catchup_hold_end() {
  local i
  [ -n "$CATCHUP_HOLDER" ] || return 0
  : > "$CATCHUP_STOP"; wait "$CATCHUP_HOLDER" 2>/dev/null || true; rm -f "$CATCHUP_STOP"; CATCHUP_HOLDER=""
  for i in $(seq 1 40); do [ "$(catchup_active)" = f ] && { log "N1: catch-up session closed on N-old"; return 0; }; sleep 0.5; done
  log "N1: N-old still shows a catch-up session"; return 1
}
# One line from N-old's database alone (QA N1, coco): the recorded and the effective
# writer state, whether a catch-up session is alive, the verifier's frozen, the scope
# rows and whether the writer could write now. Returns 1 if the writer could write or
# frozen is true, 5 if N-old cannot be read. cutover.sh writer-check, preflight and
# rollback.sh print it.
writer_check() {
  local line
  line=$(newapi_sql -c "select case when to_regclass('cutover_ro.handover_state_rec') is null then 'writer_check|interface=absent'
    else 'writer_check|recorded=' || coalesce((select r.state || ':' || r.handover_id from cutover_ro.handover_state_rec r where r.source_instance = 'fluxgate-sub2api-t'), '-')
      || '|effective=' || coalesce((select h.state from cutover_ro.handover_state h where h.source_instance = 'fluxgate-sub2api-t'), '-')
      || '|catchup_session=' || cutover_ro.catchup_active()
      || '|frozen=' || coalesce((select bool_or(w.frozen) from cutover_ro.cutover_writer_handoff w), false)
      || '|scope_rows=' || (select count(*) from cutover_ro.reverse_scope)
      || '|writer_can_write=' || (cutover_ro.catchup_active()
            and exists (select 1 from cutover_ro.handover_state h join cutover_ro.reverse_scope s on s.handover_id = h.handover_id
                         where h.source_instance = 'fluxgate-sub2api-t' and h.state = 'new_frozen')) end" </dev/null) || { echo "writer_check|unreadable"; return 5; }
  echo "$line"
  case "$line" in *'|frozen=true'*|*'|writer_can_write=true'*) return 1 ;; esac
  return 0
}
# QA N1: drop catch-up scope rows (all, or all but one handover's). Nothing is
# writable without a session anyway; this keeps no stale scope behind.
nold_scope_clear() { # [handover id to keep]
  local have
  have=$(newapi_sql -c "select to_regclass('cutover_ro.reverse_scope') is not null" </dev/null) || return 1
  [ "$have" = t ] || return 0
  newapi_sql -q -c "delete from cutover_ro.reverse_scope where handover_id <> '${1:-}'" </dev/null >/dev/null
}

# QA H1/H2 (PR #45): the catch-up's mapping, by stable ids only. Reads T's import
# receipts (cutover_ro.t_users / t_keys, as T's owner) and writes N-old's
# cutover_ro.reverse_scope for handover $1 (as N-old's owner). The whole batch is
# refused (return 3, scope for this handover left empty) if any mapping is missing,
# ambiguous, duplicated or conflicting:
#   receipt_type    a receipt of this source with an entity_type other than 'user'
#                   or 'key' (key receipts are entity_type 'key' only, QA L4)
#   receipts>1      a T user with more than one user receipt
#   key_receipts>1  a T key with more than one key receipt
#   token_mapped_twice  two T keys map to the same N-old token (ref nt:<token id>;
#                   security H2b. The receipts primary key (source_instance,
#                   entity_type, source_id) rules it out today; checked anyway in
#                   case 253 changes the key. Was key_source_twice.)
#   key_no_receipt  a T key created before opening has no key receipt
#   mapped_twice    two T users mapped to the same N-old user
#   n_missing       the receipt names an N-old user that does not exist
#   no_receipt      a T user created before opening has no receipt (it cannot be a
#                   customer registered on T)
#   receipt_and_ledger  a T user has a receipt and was also registered by
#                   register_t_user for this handover
#   key_owner       a T key's receipt names a missing N-old token, or a token of
#                   another user than the one the T user's receipt maps to
# Receipts are read for source_instance = the T database setting
# cutover.receipt_source_instance, default 'new-api' (sql/reverse-source-t.sql).
# T users whose receipt names an N-old admin or root (role >= 10: admin 10, root 100; the
# importer brings them over as T users, README §2) are left out of the scope and
# counted (admin_excluded); the writer can never touch them, and any change T made
# to them fails release's per-user reconciliation (exit 4). Prints only
# "scope|...", "refuse|<ref>|<reason>" and counts (ids, no names). Return 5 = a
# database could not be read or written.
reverse_scope_write() { # handover_id
  local hid=$1 open_at m k out
  open_at=$(cat "$STATE_DIR/open_at" 2>/dev/null || true)
  [ -n "$open_at" ] || { echo "refuse|-|open_at_missing"; return 3; }
  m=$(t_sql -c "select u.t_user_id || ',' || coalesce(u.n_user_id::text, '') || ',' || coalesce(u.receipt_count, 0) || ','
                       || (x.created_at < '$open_at'::timestamptz)
                  from cutover_ro.t_users u join users x on x.id = u.t_user_id where u.role = 'user' order by u.t_user_id" </dev/null) || return 5
  k=$(t_sql -c "select k.t_key_id || ',' || k.t_user_id || ',' || coalesce(k.n_token_id::text, '') || ','
                       || (select count(*) from cutover_import_receipts c where c.source_instance = coalesce(nullif(current_setting('cutover.receipt_source_instance', true), ''), 'new-api') and c.entity_type = 'key' and c.target_id = k.t_key_id)
                       || ',' || (x.created_at < '$open_at'::timestamptz)
                  from cutover_ro.t_keys k join cutover_ro.t_users u on u.t_user_id = k.t_user_id join api_keys x on x.id = k.t_key_id
                 where u.role = 'user' order by k.t_key_id" </dev/null) || return 5
  local rt rsrc
  rt=$(t_sql -c "select count(*) from cutover_import_receipts c where c.source_instance = coalesce(nullif(current_setting('cutover.receipt_source_instance', true), ''), 'new-api') and c.entity_type not in ('user', 'key')" </dev/null) || return 5
  rsrc=$(t_sql -c "select coalesce(nullif(current_setting('cutover.receipt_source_instance', true), ''), 'new-api')" </dev/null) || return 5
  out=$( { echo "begin;"
    echo "create temp table m(tid bigint, nid bigint, rc int, before_open boolean); copy m from stdin with (format csv);"
    printf '%s\n' "$m" | grep . || true; echo '\.'
    echo "create temp table mk(tkid bigint, tid bigint, ntid bigint, rc int, before_open boolean); copy mk from stdin with (format csv);"
    printf '%s\n' "$k" | grep . || true; echo '\.'
    cat <<SQL
create temp table excl as select m.tid from m join users u on u.id = m.nid where u.role >= 10;
create temp table rf(ref text, reason text);
insert into rf select 't:' || tid, 'receipts>1' from m where rc > 1;
insert into rf select 'n:' || nid, 'mapped_twice' from m where nid is not null group by nid having count(*) > 1;
insert into rf select 't:' || m.tid, 'n_missing' from m where m.nid is not null and not exists (select 1 from users u where u.id = m.nid);
insert into rf select 't:' || m.tid, 'no_receipt' from m where m.nid is null and m.before_open;
insert into rf select 't:' || m.tid, 'receipt_and_ledger' from m join cutover_ro.reverse_registered r on r.t_user_id = m.tid and r.handover_id = '$hid' where m.nid is not null;
insert into rf select '-', 'receipt_type' where $rt > 0;
insert into rf select 't:' || mk.tid, 'key_receipts>1' from mk where mk.rc > 1;
insert into rf select 'nt:' || mk.ntid, 'token_mapped_twice' from mk where mk.ntid is not null group by mk.ntid having count(*) > 1;
insert into rf select 't:' || mk.tid, 'key_no_receipt' from mk where mk.ntid is null and mk.before_open and mk.tid not in (select tid from excl);
insert into rf select 't:' || mk.tid, 'key_owner' from mk join m on m.tid = mk.tid left join tokens t on t.id = mk.ntid
  where mk.ntid is not null and mk.tid not in (select tid from excl) and (t.id is null or m.nid is null or t.user_id <> m.nid);
select 'refuse|' || ref || '|' || reason from rf order by 1;
delete from cutover_ro.reverse_scope where handover_id = '$hid';
insert into cutover_ro.reverse_scope(handover_id, t_user_id, n_user_id)
  select '$hid', m.tid, m.nid from m where m.tid not in (select tid from excl) and (select count(*) from rf) = 0;
select 'scope|mapped=' || count(*) filter (where n_user_id is not null) || '|registered_on_t=' || count(*) filter (where n_user_id is null)
       || '|admin_excluded=' || (select count(*) from excl) || '|receipt_source=$rsrc' from cutover_ro.reverse_scope where handover_id = '$hid';
commit;
SQL
  } | newapi_sql -q 2>/dev/null) || return 5
  printf '%s\n' "$out"
  printf '%s\n' "$out" | grep -q '^refuse|' && return 3
  printf '%s\n' "$out" | grep -q '^scope|' || return 5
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
# R3 (security, PR #45): a Redis that cannot be read (container down, wrong password,
# NOAUTH, any error line) is UNKNOWN, never 0. The function then prints "unknown" and
# returns 1; every caller stops (drain, open, rollback's N6 wait) and keeps the state.
# The password never appears in a process argument list (security info d857e52): it
# goes to docker exec through a private --env-file (0600, removed right after; sudo
# would drop a variable passed by name).
redis_inflight_keys() { # container envfile -> count of in-flight reservation and slot keys
  local out rc=0 ef
  ef=$(umask 077; mktemp "${TMPDIR:-/tmp}/cutover-redis.XXXXXX") || { log "R3: cannot create a private env file; in-flight state UNKNOWN"; echo unknown; return 1; }
  { printf 'REDISCLI_AUTH='; $SUDO grep -E '^(REDIS_PASSWORD|T_REDIS_PASSWORD)=' "$2" | head -1 | cut -d= -f2-; } > "$ef" 2>/dev/null || true
  out=$($DOCKER exec --env-file "$ef" "$1" redis-cli --no-auth-warning PING </dev/null 2>&1) || rc=$?
  if [ "$rc" != 0 ] || [ "$out" != PONG ]; then
    rm -f "$ef"
    log "R3: Redis $1 unreadable (PING exit $rc: $(printf '%s' "$out" | head -1 | cut -c1-80)); in-flight state UNKNOWN"
    echo unknown; return 1
  fi
  out=$($DOCKER exec --env-file "$ef" "$1" redis-cli --no-auth-warning --scan --count 1000 </dev/null 2>&1) || rc=$?
  rm -f "$ef"
  if [ "$rc" != 0 ] || printf '%s\n' "$out" | grep -qE '^(\(error\) |ERR |NOAUTH |WRONGPASS |Could not connect|Error: )'; then
    log "R3: Redis $1 scan failed (exit $rc); in-flight state UNKNOWN"
    echo unknown; return 1
  fi
  printf '%s\n' "$out" | grep -cE '^(billing:inflight|concurrency:(account|user))' || true
}
mkdir -p "$STATE_DIR"
