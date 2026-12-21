#!/usr/bin/env bash
# Roll back to N-old (new-api) + S-old (existing sub2api). README §5.
#   state new_writable -> new_frozen -> old_writable   (after opening)
#   state old_frozen   -> old_writable                 (abort before opening)
# - T has taken NO business write since opening: direct rollback.
# - T has taken business writes (counts, totals or content fingerprints of the
#   business tables differ from the open watermark, security L1): direct rollback
#   is forbidden (it would lose or double them). Second half (security M3):
#     1. T frozen for good: app sealed, t-final-watermark (T's DB stays up)
#     2. N-old (app still sealed) still equals its sealed watermark; per-user
#        "before" ledger
#     3. reverse catch-up tool (gateway, GATE_REVERSE_TOOL, pinned path + sha256)
#        writes T's changes since opening into N-old's database
#     4. per-user reconciliation, T final vs N-old: balance, status, enabled keys
#        with expiry, password, and charges since opening = change in N-old's
#        used quota and consume-log rows (reverse-reconcile.diff must be empty)
#     5. newapi-caughtup.txt and t-final-watermark.txt become the guard baselines
#        (marker reverse.done), then the normal rollback continues.
#   Until the tool is delivered and pinned, step 3 is unavailable: the site stays
#   in maintenance, state stays new_frozen, exit 3. The tool must declare coverage
#   of every N3 field (`tool capabilities`, REVERSE-SOURCE-CONTRACT.md §4), T must
#   not have changed a field N-old cannot hold, and gateway's independent
#   verifier (cutover-replay reconcile, SELECT-only roles) must find no
#   difference; otherwise refused (3) or failed (1), state new_frozen.
# Before T is sealed its in-flight billing drains (security N6). A re-run in state
# old_writable that finds a live handover record completes the archive (N4).
# N-old is reopened only after its data equals the baseline (G6). On success all
# per-handover files move to $STATE_DIR/archive.<handover_id>/.
# Outcomes after maintenance is on are logged with distinct tags; every one of them
# leaves the site in maintenance and the state where it was (new_frozen after
# opening). The decision comes from release's own checks; gateway's verifier
# output is classified for the log only.
#   ROLLBACK REFUSED                     exit 3  preconditions not met (no tool,
#                                                coverage, T-only fields, pins)
#   ROLLBACK STOPPED (RECONCILE DIFFERENCE)  exit 4  release's own per-user or
#                                                N-old-only reconciliation differs
#   ROLLBACK STOPPED (READ ERROR)        exit 5  a database release must read is
#                                                unreadable or returned nothing
#   ROLLBACK STOPPED (VERIFIER FAILED)   exit 6  gateway's verifier exited nonzero
#   FATAL                                exit 1  any other error
# Diagnostics (QA M1, coco/gateway (a)): the tool's and the verifier's raw output
# goes only to 0600 files in a private temporary directory outside STATE_DIR and the
# evidence, removed when rollback.sh exits. STATE_DIR and release.log get only the
# whitelisted structured lines (counts, "account=<ref> field=<f> reason=<r>",
# reconcile_differences=N) and one fixed reason category (dsn_invalid, auth_failed,
# connect_failed, permission_denied, interface_mismatch, not_frozen,
# reconcile_difference, verifier_failed, tool_failed, refused). A final check
# removes any line that still contains a password from PIN_REVERSE_ENV_FILE.
# Exit: 0 rolled back (or nothing to do), 1 error, 3 refused, 4 reconcile
# difference, 5 read error, 6 verifier failed; state kept in every nonzero case.
set -Eeuo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
: "${PINS:=$here/../PINS.env}"
take_lock
archive_handover() { # [note] - close this handover: record and every per-handover file -> archive.<id>
  local hid f
  hid=$(grep '^handover_id=' "$HRECORD" 2>/dev/null | cut -d= -f2 || true)
  [ -n "$hid" ] || hid="norecord-$(date -u +%Y%m%dT%H%M%SZ)"
  if [ -e "$HRECORD" ]; then
    grep -q '^rolled_back_at=' "$HRECORD" || printf 'rolled_back_at=%s\n' "$(date -u +%FT%TZ)" >> "$HRECORD"
    [ -n "${1:-}" ] && printf 'archive_note=%s at %s\n' "$1" "$(date -u +%FT%TZ)" >> "$HRECORD"
    [ -e "$STATE_DIR/reverse.done" ] && ! grep -q '^reverse_' "$HRECORD" && sed 's/^/reverse_/' "$STATE_DIR/reverse.done" >> "$HRECORD"
  fi
  # QA M4 / coco-gateway (b): N-old's writer state leaves new_frozen before anything
  # moves, so an archived handover never reads as frozen (cutover_writer_handoff)
  # and the catch-up writer's scope is empty. A failure here keeps the record live;
  # a re-run retries.
  nold_writer_state archived "$hid" || die "N-old writer state could not be set to archived (cutover_ro.handover_state); handover $hid not archived, re-run rollback.sh"
  # R2 (security, PR #45): the per-handover files move first and the record is
  # renamed last. The live record is the commit marker: a kill anywhere before the
  # rename leaves it live, preflight refuses (N4), and a re-run of rollback.sh
  # finishes the move. Leftover files without a live record (an archive killed by an
  # older version) are refused by preflight too, and a re-run archives them.
  mkdir -p "$STATE_DIR/archive.$hid"
  for f in "$STATE_DIR"/*; do
    case "${f##*/}" in handover.state|handover.state.tmp|handover.record*|release.log|archive.*) continue ;; esac
    mv -f "$f" "$STATE_DIR/archive.$hid/"
  done
  # drill only: prove the kill window (README §5.1, drill R2)
  [ "${CUTOVER_DRILL_KILL_AT:-}" = archive-before-record ] && { log "drill: killed between moving the files and renaming the record"; kill -KILL $$; }
  [ -e "$HRECORD" ] && mv -f "$HRECORD" "$HRECORD.$hid"
  ARCHIVED_HID=$hid
  log "handover $hid archived to archive.$hid"
}
# L3: a rollback needs the state file. Without it STATE_DIR is wrong or lost, and
# "nothing to roll back" could be said while T is the writer.
[ -e "$HSTATE" ] || die "no handover state file $HSTATE (wrong STATE_DIR or state lost); refusing"
state_sane || die "handover state is not trustworthy; refusing to roll back"
st=$(hstate)
case "$st" in
  new_writable|new_frozen|old_frozen) ;;
  old_writable)
    # N4: killed after "advance ... old_writable" but before the archive. Finish it,
    # so the next handover gets a new id and fresh watermarks.
    if [ -e "$HRECORD" ]; then
      log "N4: state old_writable with a live handover record: completing the archive of an interrupted rollback"
      archive_handover "archive completed on re-run"; exit 0
    fi
    lo=$(handover_leftovers | tr '\n' ' ')
    if [ -n "$lo" ]; then
      log "R2: state old_writable, no live record, but files of an earlier handover remain ($lo): archiving them"
      archive_handover "leftovers archived on re-run"; exit 0
    fi
    log "handover state is old_writable: nothing to roll back"; exit 0 ;;
  *) die "unknown handover state $st" ;;
esac
refuse() { log "ROLLBACK REFUSED: $*. State $(hstate), site in maintenance."; exit 3; }
differ() { log "ROLLBACK STOPPED (RECONCILE DIFFERENCE): $*. State $(hstate), site in maintenance."; exit 4; }
readerr() { log "ROLLBACK STOPPED (READ ERROR): $*. State $(hstate), site in maintenance."; exit 5; }
verifail() { log "ROLLBACK STOPPED (VERIFIER FAILED): $*. State $(hstate), site in maintenance."; exit 6; }
# read SQL file $3 from database $2 (t|n|s) into $1; nonzero or empty output = read error
rd() { local out=$1 db=$2 f=$3 rc=0
  case "$db" in t) t_sql < "$f" > "$out.tmp" || rc=$? ;; n) newapi_sql < "$f" > "$out.tmp" || rc=$? ;; s) sold_sql < "$f" > "$out.tmp" || rc=$? ;; esac
  [ $rc = 0 ] && [ -s "$out.tmp" ] || { rm -f "$out.tmp"; readerr "$(case $db in t) echo T;; n) echo N-old;; s) echo S-old;; esac) database unreadable or empty result ($(basename "$f"), psql exit $rc)"; }
  mv -f "$out.tmp" "$out"; }
# raw tool output: private directory, removed on exit (stale ones from a killed run too)
for f in "${TMPDIR:-/tmp}"/cutover-raw.*; do [ -d "$f" ] && [ -O "$f" ] && rm -rf "$f"; done
RAW_DIR=$(umask 077; mktemp -d "${TMPDIR:-/tmp}/cutover-raw.XXXXXX") || die "cannot create a private directory for raw tool output"
chmod 700 "$RAW_DIR"; trap 'rm -rf "$RAW_DIR"' EXIT
SAFE_LINE='^(reverse_[a-z_]+=[0-9]+|account=[nt]:[0-9]+ field=[a-z_]+ reason=[a-z_]+|reconcile_differences=[0-9]+)$'
safe_lines() { grep -E "$SAFE_LINE" "$1" || true; }
diag_category() { # rawfile rc fallback -> one fixed category, never text from the file
  local f=$1
  if [ "$2" = 3 ]; then echo refused
  elif grep -qE '^account=[nt]:[0-9]+ ' "$f"; then echo reconcile_difference
  elif grep -qiE 'invalid (dsn|uri|url|port|connection)|missing "=" after|cannot parse|invalid integer value|unrecognized connection|invalid sslmode|parse error' "$f"; then echo dsn_invalid
  elif grep -qiE 'password authentication failed|no password supplied|authentication failed|SASL' "$f"; then echo auth_failed
  elif grep -qiE 'not the frozen handover|not frozen' "$f"; then echo not_frozen
  elif grep -qiE 'interface (version )?mismatch|unsupported interface' "$f"; then echo interface_mismatch
  elif grep -qiE 'permission denied|row-level security' "$f"; then echo permission_denied
  elif grep -qiE 'could not connect|connection refused|could not translate host|no such host|timeout|server closed|is the server running|dial tcp|connect: ' "$f"; then echo connect_failed
  else echo "$3"; fi
}
# every password in the reverse DSN file (URL user info, "user:pw@", password=...)
dsn_secrets() { [ -s "${PIN_REVERSE_ENV_FILE:-}" ] || return 0
  sed -n 's/^[A-Za-z_][A-Za-z0-9_]*=//p' "$PIN_REVERSE_ENV_FILE" | while IFS= read -r v; do
    v=${v#\"}; v=${v%\"}; v=${v#\'}; v=${v%\'}
    printf '%s\n' "$v" | sed -nE 's#^([a-z]+://)?[^@]*:([^@]+)@.*#\2#p'
    printf '%s\n' "$v" | sed -nE 's#.*[Pp][Aa][Ss][Ss][Ww][Oo][Rr][Dd]=([^ &]+).*#\1#p'
  done | awk 'length($0) >= 4' | sort -u; }
leak_check() { # drop any line under STATE_DIR (and release.log) that holds a DSN password
  local pw="$RAW_DIR/secrets" f n=0
  dsn_secrets > "$pw" || true
  [ -s "$pw" ] || return 0
  for f in $(grep -rlF -f "$pw" "$STATE_DIR" 2>/dev/null || true); do
    grep -vF -f "$pw" "$f" > "$f.leak" || true; cat "$f.leak" > "$f"; rm -f "$f.leak"; n=$((n + 1))
  done
  [ $n = 0 ] || log "M1: removed lines holding a DSN password from $n file(s)"
}
"$here/switch-site.sh" fluxgate fluxgate.maintenance
"$here/switch-site.sh" pool pool.maintenance
wait_mode maintenance || die "maintenance not active"
[ "$st" = new_writable ] && { advance new_writable new_frozen; st=new_frozen; }
# N6: T's billing is asynchronous (reservations in Redis, usage rows written by a
# worker). Before T stops for good: no in-flight reservation or slot key left in
# T's Redis, and usage_logs / usage_billing_dedup unchanged over two consecutive
# reads BATCH_INTERVAL apart (as N-old's drain-proof does), then seal T.
t_usage_mark() { t_sql -c "select coalesce(max(id), 0) || ':' || count(*) || ':' || (select count(*) from usage_billing_dedup) from usage_logs"; }
t_quiesce() {
  running "$T_CTR" || return 0
  local i n same=0 tries=0 prev cur
  for i in $(seq 1 "${T_DRAIN_WAIT:-30}"); do
    n=$(redis_inflight_keys "$T_REDIS" "$T_ENV") || readerr "R3: T Redis unreadable, in-flight state UNKNOWN; T not sealed"
    [ "$n" = 0 ] && break
    log "N6: T Redis holds $n in-flight billing/concurrency keys; waiting before sealing T"; sleep 2
  done
  [ "$n" = 0 ] || die "N6: T still has $n in-flight billing/concurrency keys in Redis; T not sealed, state stays $(hstate)"
  prev=$(t_usage_mark) || readerr "T database unreadable while draining (N6)"
  while [ $same -lt 2 ]; do
    tries=$((tries + 1)); [ $tries -le 30 ] || die "N6: T usage writer did not settle (usage_logs still moving); T not sealed"
    sleep "$BATCH_INTERVAL"; cur=$(t_usage_mark) || readerr "T database unreadable while draining (N6)"
    if [ "$cur" = "$prev" ]; then same=$((same + 1)); else same=0; prev=$cur; fi
  done
  log "N6: T Redis 0 in-flight keys, usage_logs settled at max_id:count:dedup=$prev; sealing T"
  seal_ctr "$T_CTR"
}
[ "$st" = new_frozen ] && t_quiesce
wait_healthy() { for i in $(seq 1 60); do [ "$($DOCKER inspect -f '{{.State.Health.Status}}' "$1" 2>/dev/null)" = healthy ] && return 0; sleep 2; done; return 1; }

# Business tables (gateway rule: registration, top-up/refund, charges, key
# create/revoke, usage, tasks, plus the content fingerprints of users, keys,
# groups, accounts and subscriptions). Login audit rows, sessions, ops metrics,
# monitors, dashboards, outboxes and settings are not business writes.
BIZ='users|api_keys|deleted_api_key_audits|usage_logs|usage_billing_dedup|usage_billing_dedup_archive|billing_usage_entries|payment_orders|payment_audit_logs|user_subscriptions|redeem_codes|promo_code_usages|user_affiliate_ledger|user_affiliates|auth_identities|passkey_credentials|user_platform_quotas|user_allowed_groups|batch_image_jobs|batch_image_items|idempotency_records'
biz() { grep -E "^table\|($BIZ)\||^[a-z_]+\." "$1"; }
nb() { grep -E '^(users|tokens|logs|top_ups)\.' "$1"; }
NEWAPI_BASE="$STATE_DIR/newapi-sealed.txt"

# N3 coverage names (REVERSE-SOURCE-CONTRACT.md §3): the tool must declare all.
N3_FIELDS="source_reader user_balance user_status user_password user_email user_deletion user_registration usage_charges key_value key_revocation key_expiry key_quota key_group key_ip_allowlist key_limits_t_only key_model_limits user_group user_concurrency user_rpm user_subscriptions user_platform_quotas"
tool_env() { # run "$@" with the reverse DSN file loaded into its environment only
  ( set -a; [ -n "${PIN_REVERSE_ENV_FILE:-}" ] && . "$PIN_REVERSE_ENV_FILE"; set +a
    REVERSE_HANDOVER_ID=$(grep '^handover_id=' "$HRECORD" | cut -d= -f2) REVERSE_SOURCE_INSTANCE=fluxgate-sub2api-t \
    REVERSE_STATE_DIR=$STATE_DIR REVERSE_OUT_DIR=$STATE_DIR/reverse REVERSE_OPEN_AT="$(cat "$STATE_DIR/open_at" 2>/dev/null || true)" \
    REVERSE_T_OPEN_WATERMARK=$STATE_DIR/t-open-watermark.txt REVERSE_T_FINAL_WATERMARK=$STATE_DIR/t-final-watermark.txt \
    REVERSE_T_OPEN_FIXED=$STATE_DIR/t-open-fixed.txt REVERSE_NOLD_SEALED_WATERMARK=$STATE_DIR/newapi-sealed.txt \
    NEWAPI_PG=$NEWAPI_PG T_PG=$T_PG DOCKER="$DOCKER" OPEN_AT="$(cat "$STATE_DIR/open_at" 2>/dev/null || true)" "$@" )
}
# gateway's independent verifier (cutover-replay reconcile <source-instance>): reads
# cutover_n3_keys / cutover_n3_users on T (source) and N-old (target) through
# SELECT-only roles (sql/reverse-source-*.sql), and the writer state on N-old. It
# runs in a throwaway container on T's network and N-old's network (neither
# database publishes a port); the DSNs come from PIN_REVERSE_ENV_FILE and are
# passed by name only.
run_verifier() {
  local img
  nold_writer_state "$(hstate)" >/dev/null 2>&1 || return 1
  img=$($DOCKER inspect -f '{{.Config.Image}}' "$T_PG") || return 1
  ( set -a; . "$PIN_REVERSE_ENV_FILE"; set +a
    cid=$($DOCKER create --network "$T_NET" -e CUTOVER_SOURCE_DSN -e CUTOVER_TARGET_DSN \
          -v "$PIN_REVERSE_VERIFIER_PATH:/usr/local/bin/cutover-replay:ro" --entrypoint /usr/local/bin/cutover-replay "$img" reconcile fluxgate-sub2api-t) || exit 1
    $DOCKER network connect "$NEWAPI_NET" "$cid" >/dev/null || { $DOCKER rm -f "$cid" >/dev/null; exit 1; }
    $DOCKER start -a "$cid"; rc=$?; $DOCKER rm -f "$cid" >/dev/null; exit $rc )
}

reverse_catchup() {
  . "$PINS"
  [ "${GATE_REVERSE_TOOL:-open}" = closed ] && [ -n "${PIN_REVERSE_TOOL_PATH:-}" ] && [ -n "${PIN_REVERSE_TOOL_SHA256:-}" ] \
    || refuse "T took business writes since opening (t-writes-since-open.diff) and no reverse catch-up tool is pinned (GATE_REVERSE_TOOL, PIN_REVERSE_TOOL_PATH/SHA256); fix forward or deliver the tool"
  test "$(sha256sum "$PIN_REVERSE_TOOL_PATH" | cut -d' ' -f1)" = "$PIN_REVERSE_TOOL_SHA256" || die "reverse tool hash mismatch"
  # N3 coverage: the tool states which fields it carries and checks; any missing -> refuse
  local caps missing="" f trc
  caps=$("$PIN_REVERSE_TOOL_PATH" capabilities 2>/dev/null) || caps=""
  printf '%s\n' "$caps" | grep '^covers=' > "$STATE_DIR/reverse-capabilities.txt" || true
  for f in $N3_FIELDS; do printf '%s\n' "$caps" | grep -qx "covers=$f" || missing="$missing $f"; done
  [ -z "$missing" ] || refuse "reverse tool $(basename "$PIN_REVERSE_TOOL_PATH") does not declare N3 coverage of:$missing (REVERSE-SOURCE-CONTRACT.md §3, §4)"
  [ -n "${PIN_REVERSE_VERIFIER_PATH:-}" ] && [ -n "${PIN_REVERSE_VERIFIER_SHA256:-}" ] && [ -s "${PIN_REVERSE_ENV_FILE:-/nonexistent}" ] \
    || refuse "independent reverse verifier not pinned (PIN_REVERSE_VERIFIER_PATH/SHA256, PIN_REVERSE_ENV_FILE)"
  test "$(sha256sum "$PIN_REVERSE_VERIFIER_PATH" | cut -d' ' -f1)" = "$PIN_REVERSE_VERIFIER_SHA256" || die "reverse verifier hash mismatch"
  # 1. T frozen (sealed by t_quiesce); its final watermark is the reference from here on
  running "$T_CTR" && t_quiesce
  [ -s "$STATE_DIR/t-final-watermark.txt" ] || rd "$STATE_DIR/t-final-watermark.txt" t "$SQL_DIR/sub2api-counts.sql"
  rd "$STATE_DIR/t-now-watermark.txt" t "$SQL_DIR/sub2api-counts.sql"
  diff <(biz "$STATE_DIR/t-final-watermark.txt") <(biz "$STATE_DIR/t-now-watermark.txt") > /dev/null \
    || differ "T changed after it was sealed (t-final-watermark)"
  # N3: fields only T holds (concurrency, RPM, allowed groups, subscriptions, platform
  # quotas, key blocklist and 5h/1d/7d limits) cannot be carried back: unchanged since
  # opening, or refuse.
  [ -s "$STATE_DIR/t-open-fixed.txt" ] || refuse "t-open-fixed.txt (T-only fields at opening) is missing; cannot prove N3"
  rd "$STATE_DIR/t-final-fixed.txt" t "$SQL_DIR/t-user-fixed.sql"
  "$here/reverse-reconcile.sh" t-fixed "$STATE_DIR/t-open-fixed.txt" "$STATE_DIR/t-final-fixed.txt" "$STATE_DIR" > /dev/null \
    || refuse "T changed fields N-old cannot hold since opening: $(tr '\n' ';' < "$STATE_DIR/t-fixed.diff") (t-fixed.diff)"
  # QA H1/H2, coco/gateway (b): N-old's writer state names this handover, then the
  # catch-up's scope is written from T's receipts (stable ids only). Any missing,
  # ambiguous or conflicting mapping refuses the whole batch before N-old is touched.
  local hid src
  hid=$(grep '^handover_id=' "$HRECORD" | cut -d= -f2)
  src=$(newapi_sql -c "select to_regclass('cutover_ro.reverse_scope') is not null and to_regprocedure('cutover_ro.reverse_scope_ids()') is not null" </dev/null) \
    || readerr "N-old database unreadable (reverse interface check)"
  [ "$src" = t ] || refuse "the reverse interface is not installed on N-old (sql/reverse-source-nold.sql: reverse_scope, row-level security)"
  nold_writer_state new_frozen || readerr "N-old writer state could not be set to new_frozen (cutover_ro.handover_state)"
  local mrc=0
  reverse_scope_write "$hid" > "$STATE_DIR/reverse-scope.txt" || mrc=$?
  [ $mrc = 5 ] && readerr "T or N-old database unreadable while mapping the catch-up (reverse-scope.txt)"
  [ $mrc = 3 ] && refuse "the catch-up mapping is missing, ambiguous or conflicting; nothing written to N-old: $(grep '^refuse|' "$STATE_DIR/reverse-scope.txt" | head -5 | tr '\n' ';') (reverse-scope.txt)"
  [ $mrc = 0 ] || die "mapping failed (exit $mrc)"
  log "catch-up scope: $(grep '^scope|' "$STATE_DIR/reverse-scope.txt")"
  # 2. N-old untouched since the seal, and its per-user state before the tool.
  #    (A re-run after an interrupted tool keeps the first "before" ledgers; the
  #    tool must resume idempotently.)
  if [ ! -s "$STATE_DIR/reverse-n-before.txt" ]; then
    rd "$STATE_DIR/newapi-pre-reverse.txt" n "$SQL_DIR/newapi-counts.sql"
    diff <(nb "$STATE_DIR/newapi-sealed.txt") <(nb "$STATE_DIR/newapi-pre-reverse.txt") > "$STATE_DIR/newapi-pre-reverse.diff" \
      || differ "N-old differs from its sealed watermark before the reverse catch-up (newapi-pre-reverse.diff)"
    rd "$STATE_DIR/reverse-n-fixed-before.txt.new" n "$SQL_DIR/newapi-user-fixed.sql"
    rd "$STATE_DIR/reverse-n-before.txt.new" n "$SQL_DIR/newapi-user-ledger.sql"
    mv -f "$STATE_DIR/reverse-n-fixed-before.txt.new" "$STATE_DIR/reverse-n-fixed-before.txt"
    mv -f "$STATE_DIR/reverse-n-before.txt.new" "$STATE_DIR/reverse-n-before.txt"
  fi
  # 3. the tool: T's changes since opening -> N-old's database (app stays sealed).
  #    Contract: REVERSE-SOURCE-CONTRACT.md (reads T read-only, writes N-old only,
  #    one transaction, idempotent, never touches S-old). Exit 3 = refused.
  #    Both databases must be readable now (a stopped or unreachable N-old is a read
  #    error, not a tool failure).
  rd "$STATE_DIR/newapi-pre-tool.txt" n "$SQL_DIR/newapi-counts.sql"
  mkdir -p "$STATE_DIR/reverse"; chmod 700 "$STATE_DIR/reverse"
  log "reverse catch-up: $PIN_REVERSE_TOOL_PATH (coverage declared for $(wc -l < "$STATE_DIR/reverse-capabilities.txt") fields)"
  trc=0; ( umask 077; tool_env "$PIN_REVERSE_TOOL_PATH" catch-up --state "$STATE_DIR" > "$RAW_DIR/reverse.raw" 2>&1 ) || trc=$?
  { safe_lines "$RAW_DIR/reverse.raw"; echo "exit=$trc"; [ $trc = 0 ] || echo "category=$(diag_category "$RAW_DIR/reverse.raw" $trc tool_failed)"; } > "$STATE_DIR/reverse.out"
  leak_check
  cat "$STATE_DIR/reverse.out" >&2
  [ $trc = 3 ] && refuse "reverse tool refused (exit 3): $(grep -E '^account=' "$STATE_DIR/reverse.out" | head -5 | tr '\n' ';')"
  [ $trc = 0 ] || die "reverse tool failed (exit $trc, $(sed -n 's/^category=//p' "$STATE_DIR/reverse.out")); N-old unchanged by contract, stays new_frozen"
  # 4. independent per-user reconciliation (no PII): mapped fields, N-old-only fields
  rd "$STATE_DIR/reverse-t-final.txt" t "$SQL_DIR/t-user-ledger.sql"
  rd "$STATE_DIR/reverse-n-after.txt" n "$SQL_DIR/newapi-user-ledger.sql"
  rd "$STATE_DIR/reverse-n-fixed-after.txt" n "$SQL_DIR/newapi-user-fixed.sql"
  local rrc=0
  "$here/reverse-reconcile.sh" users "$STATE_DIR/reverse-n-before.txt" "$STATE_DIR/reverse-t-final.txt" "$STATE_DIR/reverse-n-after.txt" "$STATE_DIR" > /dev/null || rrc=$?
  [ $rrc = 0 ] || [ $rrc = 1 ] || die "reverse-reconcile.sh users failed (exit $rrc)"
  [ $rrc = 0 ] || differ "per-user reconciliation after the reverse catch-up: $(tr '\n' ';' < "$STATE_DIR/reverse-reconcile-fields.txt" | cut -c1-600) (reverse-reconcile.diff)"
  "$here/reverse-reconcile.sh" n-fixed "$STATE_DIR/reverse-n-fixed-before.txt" "$STATE_DIR/reverse-n-fixed-after.txt" "$STATE_DIR" > /dev/null || rrc=$?
  [ $rrc = 0 ] || [ $rrc = 1 ] || die "reverse-reconcile.sh n-fixed failed (exit $rrc)"
  [ $rrc = 0 ] || differ "the reverse catch-up changed N-old-only fields: $(tr '\n' ';' < "$STATE_DIR/n-fixed.diff") (n-fixed.diff)"
  # 5. gateway's independent verifier, SELECT only on both sides. Release's own
  #    checks above decide; a nonzero verifier only stops the rollback, and its
  #    output is classified for the log (difference lines or a read/database error).
  local vrc ndiff
  vrc=0; ( umask 077; run_verifier > "$RAW_DIR/verifier.raw" 2>&1 ) || vrc=$?
  { safe_lines "$RAW_DIR/verifier.raw"; echo "exit=$vrc"; [ $vrc = 0 ] || echo "category=$(diag_category "$RAW_DIR/verifier.raw" $vrc verifier_failed)"; } > "$STATE_DIR/reverse-verifier.out"
  leak_check
  if [ "$vrc" != 0 ]; then
    ndiff=$(grep -c '^account=' "$STATE_DIR/reverse-verifier.out" || true)
    if [ "$ndiff" -gt 0 ]; then
      verifail "verifier exit $vrc, category reconcile_difference, $ndiff difference line(s): $(grep '^account=' "$STATE_DIR/reverse-verifier.out" | head -5 | tr '\n' ';') (reverse-verifier.out)"
    else
      verifail "verifier exit $vrc, category $(sed -n 's/^category=//p' "$STATE_DIR/reverse-verifier.out") (no difference line; raw output not kept) (reverse-verifier.out)"
    fi
  fi
  log "per-user reconciliation OK: $(wc -l < "$STATE_DIR/reverse-expected.txt") customers (balance, status, enabled keys of every format with expiry, quota, group and IP allow-list, password, charges); T-only fields unchanged since opening; N-old-only fields untouched; verifier: $(grep -E '^reconcile_differences=' "$STATE_DIR/reverse-verifier.out" | tail -1)"
  # 6. new baselines for the rest of the rollback and for any re-run
  rd "$STATE_DIR/newapi-caughtup.txt" n "$SQL_DIR/newapi-counts.sql"
  # field names avoid "api"/"key" so secret scanners do not read the hashes as keys
  printf 't_final_watermark_sha256=%s\nnold_caughtup_watermark_sha256=%s\nusers=%s\nat=%s\n' \
    "$(sha256sum < "$STATE_DIR/t-final-watermark.txt" | cut -d' ' -f1)" "$(sha256sum < "$STATE_DIR/newapi-caughtup.txt" | cut -d' ' -f1)" \
    "$(wc -l < "$STATE_DIR/reverse-expected.txt")" "$(date -u +%FT%TZ)" > "$STATE_DIR/reverse.done.tmp"
  mv -f "$STATE_DIR/reverse.done.tmp" "$STATE_DIR/reverse.done"
}

if [ "$st" = new_frozen ]; then
  # Guard baseline: the open watermark, or after a completed reverse catch-up the
  # final T watermark it was reconciled against (security L3: never fail open).
  if [ -e "$STATE_DIR/reverse.done" ]; then
    tbase="$STATE_DIR/t-final-watermark.txt"; NEWAPI_BASE="$STATE_DIR/newapi-caughtup.txt"
    [ -s "$NEWAPI_BASE" ] || refuse "reverse.done exists but newapi-caughtup.txt is missing"
  else
    tbase="$STATE_DIR/t-open-watermark.txt"
  fi
  [ -s "$tbase" ] || refuse "guard baseline $(basename "$tbase") is missing or empty; cannot prove what T took since opening"
  rd "$STATE_DIR/t-rollback-watermark.txt" t "$SQL_DIR/sub2api-counts.sql"
  if ! diff <(biz "$tbase") <(biz "$STATE_DIR/t-rollback-watermark.txt") > "$STATE_DIR/t-writes-since-open.diff"; then
    [ -e "$STATE_DIR/reverse.done" ] && differ "T changed after the reverse catch-up (t-writes-since-open.diff)"
    log "T took business writes since opening (t-writes-since-open.diff): reverse catch-up required"
    reverse_catchup
    NEWAPI_BASE="$STATE_DIR/newapi-caughtup.txt"
  else
    log "no T business write since $([ -e "$STATE_DIR/reverse.done" ] && echo 'the reverse catch-up' || echo opening): rollback allowed"
  fi
fi
# T stops before S-old restarts: only one instance holds the upstream credentials.
running "$T_CTR" && seal_ctr "$T_CTR"
# S-old back, unchanged since it was sealed (counts, totals and content fingerprints)
unseal_ctr "$SOLD_CTR" unless-stopped
wait_healthy "$SOLD_CTR" || die "S-old not healthy; site stays in maintenance"
if [ -s "$STATE_DIR/sold-sealed.txt" ]; then
  s() { grep -E '^(users|api_keys|usage_logs|usage_billing_dedup|groups|accounts)\.|^table\|(users|api_keys|accounts|groups|usage_logs)\|' "$1"; }
  diff <(s "$STATE_DIR/sold-sealed.txt") <(sold_sql < "$SQL_DIR/sub2api-counts.sql" | s /dev/stdin) > "$STATE_DIR/sold-rollback.diff" \
    || die "S-old differs from its sealed watermark (sold-rollback.diff); site stays in maintenance"
  log "S-old data equals its sealed watermark"
fi
# N-old back, with exactly the sealed (or caught-up and reconciled) balances, keys and logs
unseal_ctr "$NEWAPI_CTR" always
wait_healthy "$NEWAPI_CTR" || die "N-old not healthy; site stays in maintenance"
if [ -s "$NEWAPI_BASE" ]; then
  diff <(nb "$NEWAPI_BASE") <(newapi_sql < "$SQL_DIR/newapi-counts.sql" | nb /dev/stdin) > "$STATE_DIR/newapi-rollback.diff" \
    || die "N-old differs from its baseline $(basename "$NEWAPI_BASE") (newapi-rollback.diff); site stays in maintenance"
  log "N-old data equals its baseline $(basename "$NEWAPI_BASE")"
fi
"$here/switch-site.sh" fluxgate "${ROLLBACK_SITE:-fluxgate.pre-cutover}"
"$here/switch-site.sh" pool "${ROLLBACK_POOL_SITE:-pool.pre-cutover}"
wait_not_mode maintenance || die "pre-cutover site not served yet (nginx still answering maintenance)"
# Phase markers go first (security L2): a kill after this line leaves state
# new_frozen/old_frozen without markers (rollback.sh re-runs and finishes), never
# old_writable with stale markers that would let `cutover.sh handover` skip phases.
rm -f "$STATE_DIR"/phase.*.done
advance "$st" old_writable
# Close this handover: record and every per-handover file go to archive.<id>, so a
# later attempt is a new handover that starts from fresh watermarks. A kill before
# this completes is finished by the next run (N4, old_writable branch above).
archive_handover
log "rolled back to N-old + S-old (handover $ARCHIVED_HID$([ -e "$STATE_DIR/archive.$ARCHIVED_HID/reverse.done" ] && echo ', after reverse catch-up and per-user reconciliation'); files in archive.$ARCHIVED_HID)"
