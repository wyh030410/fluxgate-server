#!/usr/bin/env bash
# Roll back to new-api. Two cases (README §5):
#  - sub2api has taken NO business write since it was opened (or was never
#    opened): direct rollback is allowed. This script does it.
#  - sub2api has taken a business write: direct rollback is forbidden (it would
#    lose or double those writes). The script keeps/places the site in
#    maintenance and stops; the reverse catch-up (gateway tool, README §5.2)
#    or a forward fix is required.
set -Eeuo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
take_lock
"$here/switch-site.sh" fluxgate fluxgate.maintenance
"$here/switch-site.sh" pool pool.maintenance
if [ -f "$STATE_DIR/sub2api-open-watermark.txt" ]; then
  sub2api_sql < "$SQL_DIR/sub2api-counts.sql" > "$STATE_DIR/sub2api-rollback-watermark.txt"
  # Business writes only (gateway rule: registration, top-up/refund, charges,
  # key create/revoke, usage, tasks). Login audit rows, sessions, ops metrics,
  # monitors, dashboards, outboxes and settings are not business writes.
  BIZ='users|api_keys|deleted_api_key_audits|usage_logs|usage_billing_dedup|usage_billing_dedup_archive|billing_usage_entries|payment_orders|payment_audit_logs|user_subscriptions|redeem_codes|promo_code_usages|user_affiliate_ledger|user_affiliates|auth_identities|passkey_credentials|user_platform_quotas|user_allowed_groups|batch_image_jobs|batch_image_items|idempotency_records'
  biz() { grep -E "^table\|($BIZ)\||^[a-z_]+\." "$1"; }
  if ! diff <(biz "$STATE_DIR/sub2api-open-watermark.txt") <(biz "$STATE_DIR/sub2api-rollback-watermark.txt") > "$STATE_DIR/sub2api-writes-since-open.diff"; then
    log "ROLLBACK REFUSED: sub2api took business writes since open (see sub2api-writes-since-open.diff). Site stays in maintenance. Run the reverse catch-up or fix forward."
    exit 3
  fi
  log "no sub2api business write since open: direct rollback allowed"
fi
$DOCKER update --restart=always "$NEWAPI_CTR" >/dev/null
$DOCKER start "$NEWAPI_CTR" >/dev/null
for i in $(seq 1 60); do
  [ "$($DOCKER inspect -f '{{.State.Health.Status}}' "$NEWAPI_CTR" 2>/dev/null)" = healthy ] && break; sleep 2
done
[ "$($DOCKER inspect -f '{{.State.Health.Status}}' "$NEWAPI_CTR")" = healthy ] || die "new-api not healthy; site stays in maintenance"
if [ -f "$STATE_DIR/newapi-sealed.txt" ]; then
  # new-api must come back with exactly the sealed balances, keys and logs
  newapi_sql < "$SQL_DIR/newapi-counts.sql" > "$STATE_DIR/newapi-after-rollback.txt"
  b() { grep -E '^(users|tokens|logs|top_ups)\.' "$1"; }
  diff <(b "$STATE_DIR/newapi-sealed.txt") <(b "$STATE_DIR/newapi-after-rollback.txt") > "$STATE_DIR/newapi-rollback.diff" \
    || die "new-api business data differs from the sealed watermark (newapi-rollback.diff); site stays in maintenance"
  log "new-api business data equals the sealed watermark"
fi
"$here/switch-site.sh" fluxgate "${ROLLBACK_SITE:-fluxgate.pre-cutover}"
"$here/switch-site.sh" pool "${ROLLBACK_POOL_SITE:-pool.pre-cutover}"
log "rolled back to new-api"
