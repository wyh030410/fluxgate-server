#!/usr/bin/env bash
# Roll back to N-old (new-api) + S-old (existing sub2api). README §5.
#   state new_writable -> new_frozen -> old_writable   (after opening)
#   state old_frozen   -> old_writable                 (abort before opening)
# - T has taken NO business write since opening: direct rollback (this script).
# - T has taken business writes: direct rollback is forbidden (it would lose or
#   double them). The site stays in maintenance, state stays new_frozen, exit 3.
#   The reverse catch-up (gateway tool, GATE_REVERSE_TOOL) must run first.
# N-old is reopened only after its data equals the sealed watermark (G6).
set -Eeuo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
take_lock
st=$(hstate)
case "$st" in
  new_writable|new_frozen|old_frozen) ;;
  old_writable) log "handover state is old_writable: nothing to roll back"; exit 0 ;;
  *) die "unknown handover state $st" ;;
esac
"$here/switch-site.sh" fluxgate fluxgate.maintenance
"$here/switch-site.sh" pool pool.maintenance
wait_mode maintenance || die "maintenance not active"
[ "$st" = new_writable ] && { advance new_writable new_frozen; st=new_frozen; }
if [ "$st" = new_frozen ]; then
  t_sql < "$SQL_DIR/sub2api-counts.sql" > "$STATE_DIR/t-rollback-watermark.txt"
  # Business writes only (gateway rule: registration, top-up/refund, charges,
  # key create/revoke, usage, tasks). Login audit rows, sessions, ops metrics,
  # monitors, dashboards, outboxes and settings are not business writes.
  BIZ='users|api_keys|deleted_api_key_audits|usage_logs|usage_billing_dedup|usage_billing_dedup_archive|billing_usage_entries|payment_orders|payment_audit_logs|user_subscriptions|redeem_codes|promo_code_usages|user_affiliate_ledger|user_affiliates|auth_identities|passkey_credentials|user_platform_quotas|user_allowed_groups|batch_image_jobs|batch_image_items|idempotency_records'
  biz() { grep -E "^table\|($BIZ)\||^[a-z_]+\." "$1"; }
  if ! diff <(biz "$STATE_DIR/t-open-watermark.txt") <(biz "$STATE_DIR/t-rollback-watermark.txt") > "$STATE_DIR/t-writes-since-open.diff"; then
    log "ROLLBACK REFUSED: T took business writes since opening (t-writes-since-open.diff). State new_frozen, site in maintenance. Run the reverse catch-up (GATE_REVERSE_TOOL) or fix forward."
    exit 3
  fi
  log "no T business write since opening: direct rollback allowed"
fi
# T stops before S-old restarts: only one instance holds the upstream credentials.
running "$T_CTR" && seal_ctr "$T_CTR"
wait_healthy() { for i in $(seq 1 60); do [ "$($DOCKER inspect -f '{{.State.Health.Status}}' "$1" 2>/dev/null)" = healthy ] && return 0; sleep 2; done; return 1; }
# S-old back, unchanged since it was sealed
unseal_ctr "$SOLD_CTR" unless-stopped
wait_healthy "$SOLD_CTR" || die "S-old not healthy; site stays in maintenance"
if [ -s "$STATE_DIR/sold-sealed.txt" ]; then
  s() { grep -E '^(users|api_keys|usage_logs|usage_billing_dedup)\.|^table\|(users|api_keys|accounts|groups|usage_logs)\|' "$1"; }
  diff <(s "$STATE_DIR/sold-sealed.txt") <(sold_sql < "$SQL_DIR/sub2api-counts.sql" | s /dev/stdin) > "$STATE_DIR/sold-rollback.diff" \
    || die "S-old differs from its sealed watermark (sold-rollback.diff); site stays in maintenance"
  log "S-old data equals its sealed watermark"
fi
# N-old back, with exactly the sealed balances, keys and logs
unseal_ctr "$NEWAPI_CTR" always
wait_healthy "$NEWAPI_CTR" || die "N-old not healthy; site stays in maintenance"
if [ -s "$STATE_DIR/newapi-sealed.txt" ]; then
  b() { grep -E '^(users|tokens|logs|top_ups)\.' "$1"; }
  diff <(b "$STATE_DIR/newapi-sealed.txt") <(newapi_sql < "$SQL_DIR/newapi-counts.sql" | b /dev/stdin) > "$STATE_DIR/newapi-rollback.diff" \
    || die "N-old differs from its sealed watermark (newapi-rollback.diff); site stays in maintenance"
  log "N-old data equals its sealed watermark"
fi
"$here/switch-site.sh" fluxgate "${ROLLBACK_SITE:-fluxgate.pre-cutover}"
"$here/switch-site.sh" pool "${ROLLBACK_POOL_SITE:-pool.pre-cutover}"
wait_not_mode maintenance || die "pre-cutover site not served yet (nginx still answering maintenance)"
hid=$(grep '^handover_id=' "$HRECORD" 2>/dev/null | cut -d= -f2 || true)
advance "$st" old_writable
# Close this handover's record; a later attempt is a new handover with a new record.
if [ -e "$HRECORD" ]; then
  printf 'rolled_back_at=%s\n' "$(date -u +%FT%TZ)" >> "$HRECORD"
  mv -f "$HRECORD" "$HRECORD.$hid"
fi
rm -f "$STATE_DIR"/phase.*.done
log "rolled back to N-old + S-old (handover $hid)"
