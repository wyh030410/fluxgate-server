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
#   in maintenance, state stays new_frozen, exit 3.
# N-old is reopened only after its data equals the baseline (G6). On success all
# per-handover files move to $STATE_DIR/archive.<handover_id>/.
# Exit: 0 rolled back (or nothing to do), 1 error (state kept), 3 refused.
set -Eeuo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
: "${PINS:=$here/../PINS.env}"
take_lock
# L3: a rollback needs the state file. Without it STATE_DIR is wrong or lost, and
# "nothing to roll back" could be said while T is the writer.
[ -e "$HSTATE" ] || die "no handover state file $HSTATE (wrong STATE_DIR or state lost); refusing"
state_sane || die "handover state is not trustworthy; refusing to roll back"
st=$(hstate)
case "$st" in
  new_writable|new_frozen|old_frozen) ;;
  old_writable) log "handover state is old_writable: nothing to roll back"; exit 0 ;;
  *) die "unknown handover state $st" ;;
esac
refuse() { log "ROLLBACK REFUSED: $*. State $(hstate), site in maintenance."; exit 3; }
"$here/switch-site.sh" fluxgate fluxgate.maintenance
"$here/switch-site.sh" pool pool.maintenance
wait_mode maintenance || die "maintenance not active"
[ "$st" = new_writable ] && { advance new_writable new_frozen; st=new_frozen; }
wait_healthy() { for i in $(seq 1 60); do [ "$($DOCKER inspect -f '{{.State.Health.Status}}' "$1" 2>/dev/null)" = healthy ] && return 0; sleep 2; done; return 1; }

# Business tables (gateway rule: registration, top-up/refund, charges, key
# create/revoke, usage, tasks, plus the content fingerprints of users, keys,
# groups, accounts and subscriptions). Login audit rows, sessions, ops metrics,
# monitors, dashboards, outboxes and settings are not business writes.
BIZ='users|api_keys|deleted_api_key_audits|usage_logs|usage_billing_dedup|usage_billing_dedup_archive|billing_usage_entries|payment_orders|payment_audit_logs|user_subscriptions|redeem_codes|promo_code_usages|user_affiliate_ledger|user_affiliates|auth_identities|passkey_credentials|user_platform_quotas|user_allowed_groups|batch_image_jobs|batch_image_items|idempotency_records'
biz() { grep -E "^table\|($BIZ)\||^[a-z_]+\." "$1"; }
nb() { grep -E '^(users|tokens|logs|top_ups)\.' "$1"; }
NEWAPI_BASE="$STATE_DIR/newapi-sealed.txt"

reverse_catchup() {
  . "$PINS"
  [ "${GATE_REVERSE_TOOL:-open}" = closed ] && [ -n "${PIN_REVERSE_TOOL_PATH:-}" ] && [ -n "${PIN_REVERSE_TOOL_SHA256:-}" ] \
    || refuse "T took business writes since opening (t-writes-since-open.diff) and no reverse catch-up tool is pinned (GATE_REVERSE_TOOL, PIN_REVERSE_TOOL_PATH/SHA256); fix forward or deliver the tool"
  test "$(sha256sum "$PIN_REVERSE_TOOL_PATH" | cut -d' ' -f1)" = "$PIN_REVERSE_TOOL_SHA256" || die "reverse tool hash mismatch"
  # 1. T frozen: nothing may write T from here on (the tool only reads its DB)
  running "$T_CTR" && seal_ctr "$T_CTR"
  [ -s "$STATE_DIR/t-final-watermark.txt" ] || t_sql < "$SQL_DIR/sub2api-counts.sql" > "$STATE_DIR/t-final-watermark.txt"
  diff <(biz "$STATE_DIR/t-final-watermark.txt") <(t_sql < "$SQL_DIR/sub2api-counts.sql" | biz /dev/stdin) > /dev/null \
    || die "T changed after it was sealed (t-final-watermark); stays new_frozen"
  # 2. N-old untouched since the seal, and its per-user state before the tool.
  #    (A re-run after an interrupted tool keeps the first "before" ledger; the
  #    tool must resume idempotently.)
  if [ ! -s "$STATE_DIR/reverse-n-before.txt" ]; then
    diff <(nb "$STATE_DIR/newapi-sealed.txt") <(newapi_sql < "$SQL_DIR/newapi-counts.sql" | nb /dev/stdin) > "$STATE_DIR/newapi-pre-reverse.diff" \
      || die "N-old differs from its sealed watermark before the reverse catch-up (newapi-pre-reverse.diff)"
    newapi_sql < "$SQL_DIR/newapi-user-ledger.sql" > "$STATE_DIR/reverse-n-before.txt.tmp"
    mv -f "$STATE_DIR/reverse-n-before.txt.tmp" "$STATE_DIR/reverse-n-before.txt"
  fi
  # 3. the tool: T's changes since opening -> N-old's database (app stays sealed).
  #    Contract (gateway, README §5.2): reads T read-only, writes N-old only,
  #    idempotent, never touches S-old.
  log "reverse catch-up: $PIN_REVERSE_TOOL_PATH"
  NEWAPI_PG=$NEWAPI_PG T_PG=$T_PG DOCKER="$DOCKER" OPEN_AT="$(cat "$STATE_DIR/open_at" 2>/dev/null || true)" \
    "$PIN_REVERSE_TOOL_PATH" catch-up --state "$STATE_DIR" | tee "$STATE_DIR/reverse.out"
  # 4. per-user reconciliation (no PII: e-mail as md5). Expected = T final, with
  #    "import" passwords replaced by N-old's own; observed = N-old after the
  #    tool, with used quota and consume-log rows as the change since the seal.
  t_sql < "$SQL_DIR/t-user-ledger.sql" > "$STATE_DIR/reverse-t-final.txt"
  newapi_sql < "$SQL_DIR/newapi-user-ledger.sql" > "$STATE_DIR/reverse-n-after.txt"
  awk -F'|' -v OFS='|' -v E="$STATE_DIR/reverse-expected.txt" -v O="$STATE_DIR/reverse-observed.txt" '
    FILENAME == ARGV[1] { bu[$1] = $5; bl[$1] = $6; bp[$1] = $7; next }
    FILENAME == ARGV[2] { print $1, $2, $3, $4, $5, $6, ($7 == "import" ? (($1 in bp) ? bp[$1] : "missing") : $7) > E; next }
    { print $1, $2, $3, $4, $5 - (($1 in bu) ? bu[$1] : 0), $6 - (($1 in bl) ? bl[$1] : 0), $7 > O }
  ' "$STATE_DIR/reverse-n-before.txt" "$STATE_DIR/reverse-t-final.txt" "$STATE_DIR/reverse-n-after.txt"
  [ -s "$STATE_DIR/reverse-expected.txt" ] || die "T per-user ledger is empty"
  if ! diff "$STATE_DIR/reverse-expected.txt" "$STATE_DIR/reverse-observed.txt" > "$STATE_DIR/reverse-reconcile.diff"; then
    die "per-user reconciliation failed after the reverse catch-up ($(grep -c '^[-+<>][^-+]' "$STATE_DIR/reverse-reconcile.diff") lines in reverse-reconcile.diff); stays new_frozen"
  fi
  log "per-user reconciliation OK: $(wc -l < "$STATE_DIR/reverse-expected.txt") users (balance, status, enabled keys and expiry, password, charges since opening)"
  # 5. new baselines for the rest of the rollback and for any re-run
  newapi_sql < "$SQL_DIR/newapi-counts.sql" > "$STATE_DIR/newapi-caughtup.txt"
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
  t_sql < "$SQL_DIR/sub2api-counts.sql" > "$STATE_DIR/t-rollback-watermark.txt"
  [ -s "$STATE_DIR/t-rollback-watermark.txt" ] || refuse "T watermark is empty"
  if ! diff <(biz "$tbase") <(biz "$STATE_DIR/t-rollback-watermark.txt") > "$STATE_DIR/t-writes-since-open.diff"; then
    [ -e "$STATE_DIR/reverse.done" ] && die "T changed after the reverse catch-up (t-writes-since-open.diff); stays new_frozen"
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
hid=$(grep '^handover_id=' "$HRECORD" 2>/dev/null | cut -d= -f2 || true)
[ -n "$hid" ] || hid="norecord-$(date -u +%Y%m%dT%H%M%SZ)"
# Phase markers go first (security L2): a kill after this line leaves state
# new_frozen/old_frozen without markers (rollback.sh re-runs and finishes), never
# old_writable with stale markers that would let `cutover.sh handover` skip phases.
rm -f "$STATE_DIR"/phase.*.done
advance "$st" old_writable
# Close this handover: record and every per-handover file go to archive.<id>, so a
# later attempt is a new handover that starts from fresh watermarks.
if [ -e "$HRECORD" ]; then
  printf 'rolled_back_at=%s\n' "$(date -u +%FT%TZ)" >> "$HRECORD"
  [ -e "$STATE_DIR/reverse.done" ] && sed 's/^/reverse_/' "$STATE_DIR/reverse.done" >> "$HRECORD"
  mv -f "$HRECORD" "$HRECORD.$hid"
fi
mkdir -p "$STATE_DIR/archive.$hid"
for f in "$STATE_DIR"/*; do
  case "${f##*/}" in handover.state|handover.record*|release.log|archive.*) continue ;; esac
  mv -f "$f" "$STATE_DIR/archive.$hid/"
done
log "rolled back to N-old + S-old (handover $hid$([ -e "$STATE_DIR/archive.$hid/reverse.done" ] && echo ', after reverse catch-up and per-user reconciliation'); files in archive.$hid)"
