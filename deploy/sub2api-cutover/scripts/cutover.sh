#!/usr/bin/env bash
# Phased cutover new-api -> sub2api. Run one phase at a time; each phase checks
# that the previous one completed (state files in $STATE_DIR) and appends to
# $STATE_DIR/release.log. Production use requires the owner's go (README §0).
#
#   cutover.sh preflight   baseline + artifact pins, sub2api writes isolated
#   cutover.sh freeze      fluxgate.tech and the admin host -> maintenance (503)
#   cutover.sh drain       drain-proof.sh: HTTP drain, batch flush proof, seal new-api
#   cutover.sh backup      final encrypted dumps of both DBs (backup-db.sh)
#   cutover.sh import      gateway importer (pinned artifact) -> sub2api   [BLOCKED until delivered]
#   cutover.sh verify      reconcile.sh: per-user/total reconciliation must pass
#   cutover.sh open        fluxgate.tech -> sub2api; record the opening watermark
set -Eeuo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
phase=${1:?phase}
: "${PINS:=$here/../PINS.env}"     # reviewed commit + sha256 of every artifact
done_() { touch "$STATE_DIR/phase.$1.done"; log "phase $1 done"; }
need() { test -f "$STATE_DIR/phase.$1.done" || die "phase $1 has not completed"; }
take_lock

case "$phase" in
preflight)
  . "$PINS"
  # 1. baseline: anything drifted since review blocks the release (README §3)
  test "$($DOCKER inspect -f '{{.Image}}' "$NEWAPI_CTR")" = "$PIN_NEWAPI_IMAGE_ID" || die "new-api image drifted"
  test "$($DOCKER inspect -f '{{.Image}}' "$SUB2API_CTR")" = "$PIN_SUB2API_IMAGE_ID" || die "sub2api image drifted"
  ( cd / && sha256sum -c --quiet "$here/../baseline/live-files.sha256" ) || die "live nginx/static files drifted"
  # 2. candidate artifacts are exactly the reviewed ones
  ( cd "$here/.." && sha256sum -c --quiet artifacts.sha256 ) || die "candidate artifact hash mismatch"
  # 3. blocking items from README §6 must be closed in PINS
  for gate in GATE_IMPORTER GATE_REVERSE_TOOL GATE_DESKTOP GATE_PUBLIC_PRICING GATE_WEB_AUTH GATE_PRICE_POLICY GATE_LIMITED_KEYS; do
    test "${!gate:-open}" = closed || die "blocking gate $gate is still open"
  done
  # 4. sub2api must not take business writes before it is opened: registration
  #    closed, no payment provider, no promo code (README §4.1)
  sub2api_sql -c "select count(*) from payment_provider_instances where enabled" | grep -qx 0 || die "sub2api payment provider enabled"
  sub2api_sql -c "select count(*) from promo_codes where status='active'" | grep -qx 0 || die "sub2api active promo code"
  # 5. security item 4: every secret set (non-empty, length only is logged) and
  #    the outbound URL allowlist on. deploy/sub2api/docker-compose.yml still
  #    defaults these with :- (gateway PR); until it uses ${X:?} this check is
  #    the gate. Values are never printed.
  for k in POSTGRES_PASSWORD REDIS_PASSWORD JWT_SECRET TOTP_ENCRYPTION_KEY ADMIN_EMAIL ADMIN_PASSWORD; do
    n=$($SUDO awk -F= -v k="$k" '$1==k{print length(substr($0,length(k)+2))}' "$SUB2API_ENV" | tail -1)
    test "${n:-0}" -ge 16 || { test "$k" = ADMIN_EMAIL && test "${n:-0}" -gt 0; } || die "sub2api .env: $k missing or shorter than 16"
    log "sub2api .env $k length=${n}"
  done
  $SUDO grep -qx 'SECURITY_URL_ALLOWLIST_ENABLED=true' "$SUB2API_ENV" || die "sub2api .env: SECURITY_URL_ALLOWLIST_ENABLED must be true"
  test "$($SUDO stat -c %a "$SUB2API_ENV")" = 600 || die "sub2api .env is not 0600"
  done_ preflight ;;
freeze)
  need preflight
  "$here/switch-site.sh" fluxgate fluxgate.maintenance
  "$here/switch-site.sh" pool pool.maintenance
  wait_mode maintenance || die "maintenance not active"
  date -u +%FT%TZ > "$STATE_DIR/freeze_at"
  done_ freeze ;;
drain)
  need freeze
  "$here/drain-proof.sh"
  done_ drain ;;
backup)
  need drain
  bash "$here/backup-db.sh" "cutover-$(date -u +%Y%m%dT%H%M%SZ)" "$here/../backup-pubkey.asc" "$PIN_BACKUP_KEY_FPR" | tee "$STATE_DIR/backup.out"
  grep -q 'newapi consistent=yes' "$STATE_DIR/backup.out" || die "new-api dump not consistent"
  grep -q 'sub2api consistent=yes' "$STATE_DIR/backup.out" || die "sub2api dump not consistent"
  done_ backup ;;
import)
  need backup
  . "$PINS"
  test "${GATE_IMPORTER:-open}" = closed || die "BLOCKED: gateway importer not delivered (README §6)"
  # The importer is gateway's pinned artifact; it reads the sealed new-api DB
  # read-only and writes sub2api through its restricted role (README §2).
  test "$(sha256sum "$PIN_IMPORTER_PATH" | cut -d' ' -f1)" = "$PIN_IMPORTER_SHA256" || die "importer hash mismatch"
  "$PIN_IMPORTER_PATH" import --state "$STATE_DIR" | tee "$STATE_DIR/import.out"
  done_ import ;;
verify)
  need import
  "$here/reconcile.sh" post-import
  done_ verify ;;
open)
  need verify
  sub2api_sql < "$SQL_DIR/sub2api-counts.sql" > "$STATE_DIR/sub2api-open-watermark.txt"
  "$here/switch-site.sh" fluxgate fluxgate.sub2api
  "$here/switch-site.sh" pool pool.hardened
  wait_mode sub2api || die "sub2api mode not active"
  date -u +%FT%TZ > "$STATE_DIR/open_at"
  done_ open ;;
*) die "unknown phase $phase" ;;
esac
