#!/usr/bin/env bash
# Cutover N-old (new-api) + S-old (existing sub2api) -> T (new isolated sub2api,
# own database). Production use requires the owner's go (README §0).
#
#   cutover.sh preflight  pins, baseline, gates, T isolated and closed for business
#   cutover.sh freeze     fluxgate.tech and the admin host -> maintenance (503)
#   cutover.sh drain      N-old: HTTP drain, batch flush proof, seal. S-old: no
#                         in-flight state, seal. State old_writable -> old_frozen
#   cutover.sh backup     source snapshot: encrypted dumps of N-old and S-old
#   cutover.sh import     gateway importer (pinned) -> T, while T is isolated (G4)
#   cutover.sh verify     reconcile.sh: N-old ledger and S-old records vs T (G1/G2)
#   cutover.sh open       fluxgate.tech + admin host -> T. old_frozen -> new_writable
#   cutover.sh handover   all remaining phases in order; resumes after a kill;
#                         exits 2 ("already done") once new_writable
#   cutover.sh status     handover state, record and completed phases
#   cutover.sh writer-check  N-old's catch-up writer from the database alone (QA N1):
#                         one writer_check| line; exit 1 if the writer could write or
#                         frozen is true, 5 if N-old is unreadable. Read-only.
set -Eeuo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
phase=${1:?phase}
: "${PINS:=$here/../PINS.env}"     # reviewed commit + sha256 of every artifact
: "${BASELINE_FILE:=$here/../baseline/live-files.sha256}"
: "${BASELINE_ROOT:=/}"
: "${BACKUP_CMD:=bash $here/backup-db.sh}"
done_() { touch "$STATE_DIR/phase.$1.done"; log "phase $1 done"; }
isdone() { test -f "$STATE_DIR/phase.$1.done"; }
need() { isdone "$1" || die "phase $1 has not completed"; }

p_preflight() {
  [ "$(hstate)" = old_writable ] || die "handover state is $(hstate); preflight only runs before the handover"
  # N4: a live record in state old_writable is an earlier handover whose rollback was
  # killed before its archive; its watermarks and id must not be reused.
  [ -e "$HRECORD" ] && die "N4: handover record $(grep '^handover_id=' "$HRECORD" | cut -d= -f2) from an earlier attempt is still live; run rollback.sh to archive it first"
  # R2: files of an earlier handover outside its archive (watermarks, sealed counts,
  # reverse.done ...) must never be reused. Only this phase's own marker may exist.
  lo=$(handover_leftovers | grep -vx 'phase.preflight.done' | tr '\n' ' ' || true)
  [ -z "$lo" ] || die "R2: files of an earlier handover are still in $STATE_DIR ($lo); run rollback.sh to archive them first"
  # QA N1 / coco: before a new handover N-old has no catch-up scope, no session and
  # no freeze proof. Stale scope rows go; a writer state left by an earlier handover
  # (no live record any more) is archived; then the database must say so.
  nold_scope_clear || die "N1: N-old catch-up scope could not be cleared"
  rec=$(newapi_sql -c "select coalesce((select state from cutover_ro.handover_state_rec where source_instance = 'fluxgate-sub2api-t'), '-') where to_regclass('cutover_ro.handover_state_rec') is not null" </dev/null) \
    || die "N1: N-old writer state unreadable"
  case "${rec:--}" in -|archived) ;; *) log "N1: N-old writer state '$rec' left by an earlier handover; archiving it"; nold_writer_state archived "preflight-$(date -u +%Y%m%dT%H%M%SZ)" || die "N1: N-old writer state could not be archived" ;; esac
  wcl=$(writer_check) || die "N1: N-old shows a writable catch-up scope or frozen=true ($wcl)"
  log "$wcl"
  # First handover in this STATE_DIR: write the state explicitly (L3).
  [ -e "$HSTATE" ] || { printf 'old_writable\n' > "$HSTATE.tmp" && mv -f "$HSTATE.tmp" "$HSTATE"; log "handover state initialised: old_writable"; }
  . "$PINS"
  # 1. baseline: anything drifted since review blocks the release (README §3)
  test "$($DOCKER inspect -f '{{.Image}}' "$NEWAPI_CTR")" = "$PIN_NEWAPI_IMAGE_ID" || die "N-old image drifted"
  test "$($DOCKER inspect -f '{{.Image}}' "$SOLD_CTR")" = "$PIN_SOLD_IMAGE_ID" || die "S-old image drifted"
  test "$($DOCKER inspect -f '{{.Image}}' "$T_CTR")" = "$PIN_T_IMAGE_ID" || die "T image is not the reviewed candidate"
  ( cd "$BASELINE_ROOT" && sha256sum -c --quiet "$BASELINE_FILE" ) || die "live nginx/static files drifted"
  # 2. candidate artifacts are exactly the reviewed ones
  ( cd "$here/.." && sha256sum -c --quiet artifacts.sha256 ) || die "candidate artifact hash mismatch"
  # 3. blocking items from README §6 must be closed in PINS
  for gate in GATE_IMPORTER GATE_REVERSE_TOOL GATE_DESKTOP GATE_PUBLIC_PRICING GATE_WEB_AUTH GATE_PRICE_POLICY GATE_LIMITED_KEYS GATE_OAUTH_CALLBACK; do
    test "${!gate:-open}" = closed || die "blocking gate $gate is still open"
  done
  # 4. T takes no business write before it is opened: no payment provider, no
  #    promo code (registration is unreachable while T is isolated)
  t_sql -c "select count(*) from payment_provider_instances where enabled" | grep -qx 0 || die "T payment provider enabled"
  t_sql -c "select count(*) from promo_codes where status='active'" | grep -qx 0 || die "T active promo code"
  # 5. security item 4 on T: every secret set (length only is logged), env file
  #    0600, outbound URL allowlist on (fixed in target/docker-compose.yml)
  for k in T_POSTGRES_PASSWORD T_REDIS_PASSWORD T_JWT_SECRET T_TOTP_ENCRYPTION_KEY T_ADMIN_PASSWORD; do
    n=$($SUDO awk -F= -v k="$k" '$1==k{print length(substr($0,length(k)+2))}' "$T_ENV" | tail -1)
    test "${n:-0}" -ge 16 || die "T .env: $k missing or shorter than 16"
    log "T .env $k length=$n"
  done
  test "$($SUDO stat -c %a "$T_ENV")" = 600 || die "T .env is not 0600"
  $DOCKER inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$T_CTR" | grep -qx 'SECURITY_URL_ALLOWLIST_ENABLED=true' || die "T URL allowlist is off"
  # L4: T bills (standard mode; simple mode skips billing) and sends its own CSP
  $DOCKER inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$T_CTR" | grep -qx 'RUN_MODE=standard' || die "T RUN_MODE is not standard"
  $DOCKER inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$T_CTR" | grep -qx 'SECURITY_CSP_ENABLED=true' || die "T CSP is not enabled"
  # 6. G4: T unreachable from outside and unused so far
  t_isolated || die "T is not isolated (G4)"
  done_ preflight
}
p_freeze() {
  need preflight
  [ "$(hstate)" = old_writable ] || die "handover state is $(hstate), expected old_writable"
  "$here/switch-site.sh" fluxgate fluxgate.maintenance
  "$here/switch-site.sh" pool pool.maintenance
  wait_mode maintenance || die "maintenance not active"
  date -u +%FT%TZ > "$STATE_DIR/freeze_at"
  done_ freeze
}
p_drain() {
  need freeze
  # N-old: drain, flush proof, two equal watermarks, seal (idempotent on re-run)
  "$here/drain-proof.sh"
  # S-old: no in-flight reservation or slot left in Redis, then seal it so that
  # only one instance ever holds and refreshes the upstream credentials (G7)
  if running "$SOLD_CTR"; then
    local n
    for i in $(seq 1 30); do
      n=$(redis_inflight_keys "$SOLD_REDIS" "$SOLD_ENV") || die "R3: S-old Redis unreadable, in-flight state UNKNOWN; drain stopped, state $(hstate)"
      [ "$n" = 0 ] && break; sleep 2
    done
    [ "$n" = 0 ] || die "S-old still has $n in-flight billing/concurrency keys in Redis"
    log "S-old Redis: 0 in-flight reservation/slot keys"
    seal_ctr "$SOLD_CTR"
  fi
  [ -s "$STATE_DIR/sold-sealed.txt" ] || sold_sql < "$SQL_DIR/sub2api-counts.sql" > "$STATE_DIR/sold-sealed.txt"
  log "S-old sealed: $(grep -E '^usage_logs.max_id|^users.sum_balance' "$STATE_DIR/sold-sealed.txt" | tr '\n' ' ')"
  [ "$(hstate)" = old_frozen ] || advance old_writable old_frozen
  nold_writer_state old_frozen || die "N-old writer state could not be set to old_frozen (cutover_ro.handover_state); state $(hstate)"
  sold_users_check
  done_ drain
}
# S-old users (coco, README §2): only N-old customers go through the importer's
# user mapping; S-old's admins are reconciled as a separate source. The baseline is
# SOLD_BASELINE_ADMINS admins and no other account. Checked read-only after S-old is
# sealed, so the count is final. Any other account (a normal user, soft-deleted or
# not) or a different admin count stops here in old_frozen, before backup and import:
# the mapping is decided first. Reports counts and ids only. rollback.sh takes
# old_frozen back to old_writable; a re-run checks again.
: "${SOLD_BASELINE_ADMINS:=1}"
sold_users_check() {
  local out="$STATE_DIR/sold-users.txt" admins others ids
  printf '%s\n' 'begin transaction read only;' \
    "select 'role|' || role || '|' || count(*) filter (where deleted_at is null) || '|' || count(*) filter (where deleted_at is not null) from users group by role order by role;" \
    "select 'admins|' || count(*) from users where role = 'admin' and deleted_at is null;" \
    "select 'others|' || count(*) from users where role <> 'admin' or (role = 'admin' and deleted_at is not null);" \
    "select 'other_ids|' || coalesce(string_agg(id::text, ',' order by id), '') from users where role <> 'admin' or (role = 'admin' and deleted_at is not null);" \
    'commit;' | sold_sql > "$out" || die "S-old users unreadable"
  admins=$(sed -n 's/^admins|//p' "$out"); others=$(sed -n 's/^others|//p' "$out"); ids=$(sed -n 's/^other_ids|//p' "$out")
  [ -n "$admins" ] && [ -n "$others" ] || die "S-old users unreadable (empty result)"
  if [ "$admins" != "$SOLD_BASELINE_ADMINS" ] || [ "$others" != 0 ]; then
    die "S-old USERS DIFFER from the baseline ($SOLD_BASELINE_ADMINS admin, 0 other): admins $admins, other accounts $others (ids: ${ids:-none}); by role (active|deleted): $(grep '^role|' "$out" | cut -d'|' -f2- | tr '\n' ' ')- state stays old_frozen; decide the mapping first (README §2)"
  fi
  log "S-old users: $admins admin, 0 other accounts (baseline)"
}
p_backup() {
  need drain
  . "$PINS"
  $BACKUP_CMD "cutover-$(date -u +%Y%m%dT%H%M%SZ)" "$here/../backup-pubkey.asc" "$PIN_BACKUP_KEY_FPR" | tee "$STATE_DIR/backup.out"
  grep -q 'newapi consistent=yes' "$STATE_DIR/backup.out" || die "N-old dump not consistent"
  grep -q 'sub2api consistent=yes' "$STATE_DIR/backup.out" || die "S-old dump not consistent"
  { echo "source snapshot (handover $(grep '^handover_id=' "$HRECORD" | cut -d= -f2))"
    grep -E 'consistent=|BACKUP_DIR=' "$STATE_DIR/backup.out"
    echo "N-old sealed watermark sha256=$(sha256sum < "$STATE_DIR/newapi-sealed.txt" | cut -d' ' -f1) $(grep -E '^(users.sum_quota|logs.max_id|tokens.sum_used_quota)\|' "$STATE_DIR/newapi-sealed.txt" | tr '\n' ' ')"
    echo "S-old sealed watermark sha256=$(sha256sum < "$STATE_DIR/sold-sealed.txt" | cut -d' ' -f1) $(grep -E '^(users.sum_balance|usage_logs.max_id|usage_logs.count)\|' "$STATE_DIR/sold-sealed.txt" | tr '\n' ' ')"
  } > "$STATE_DIR/source-snapshot.txt"
  log "$(tr '\n' ';' < "$STATE_DIR/source-snapshot.txt")"
  done_ backup
}
p_import() {
  need backup
  [ "$(hstate)" = old_frozen ] || die "handover state is $(hstate), expected old_frozen"
  . "$PINS"
  test "${GATE_IMPORTER:-open}" = closed || die "BLOCKED: gateway importer not delivered (README §6)"
  test "$(sha256sum "$PIN_IMPORTER_PATH" | cut -d' ' -f1)" = "$PIN_IMPORTER_SHA256" || die "importer hash mismatch"
  t_isolated || die "T is not isolated (G4); refusing to import"
  [ -s "$STATE_DIR/t-pre-import.txt" ] || t_sql < "$SQL_DIR/sub2api-counts.sql" > "$STATE_DIR/t-pre-import.txt"
  # Importer contract (gateway, README §4.1): reads the sealed N-old and S-old
  # databases read-only, writes T only; excludes users_pw_backup; history usage
  # as records without billing (G2); idempotent on re-run (keyed by source ID).
  # L11: every source connection uses SOURCE_PGOPTIONS (read-only transactions;
  # `docker exec -e PGOPTIONS=...`), and both sources are proven unchanged after.
  # SOURCE_NEWAPI_DB_USER / SOURCE_SOLD_DB_USER name a SELECT-only role on each source
  # when the owner has approved one (README §9; the drill uses cutover_reverse_ro):
  # then neither SET default_transaction_read_only=off nor BEGIN READ WRITE can write.
  NEWAPI_PG=$NEWAPI_PG SOLD_PG=$SOLD_PG T_PG=$T_PG T_CTR=$T_CTR DOCKER="$DOCKER" \
  SOURCE_PGOPTIONS='-c default_transaction_read_only=on' \
  SOURCE_NEWAPI_DB_USER="${SOURCE_NEWAPI_DB_USER:-}" SOURCE_SOLD_DB_USER="${SOURCE_SOLD_DB_USER:-}" \
    "$PIN_IMPORTER_PATH" import --state "$STATE_DIR" | tee "$STATE_DIR/import.out"
  # N3: the importer records where every T user and key came from
  # (REVERSE-SOURCE-CONTRACT.md §2); the reverse reconciliation keys on it.
  t_sql -c "select to_regclass('public.cutover_import_receipts') is not null" | grep -qx t \
    || die "N3: T has no cutover_import_receipts table after the import (importer contract)"
  nb() { grep -E '^(users|tokens|logs|top_ups)\.' "$1"; }
  sb() { grep -E '^(users|api_keys|usage_logs|usage_billing_dedup|groups|accounts)\.|^table\|' "$1"; }
  diff <(nb "$STATE_DIR/newapi-sealed.txt") <(newapi_sql < "$SQL_DIR/newapi-counts.sql" | nb /dev/stdin) > "$STATE_DIR/newapi-post-import.diff" \
    || die "L11: N-old changed during the import (newapi-post-import.diff)"
  diff <(sb "$STATE_DIR/sold-sealed.txt") <(sold_sql < "$SQL_DIR/sub2api-counts.sql" | sb /dev/stdin) > "$STATE_DIR/sold-post-import.diff" \
    || die "L11: S-old changed during the import (sold-post-import.diff)"
  log "L11: N-old and S-old unchanged by the import"
  done_ import
}
p_verify() {
  need import
  t_isolated || die "T is not isolated (G4)"
  "$here/reconcile.sh" post-import
  done_ verify
}
p_open() {
  need verify
  # The state leads the traffic: T becomes the writer (new_writable) BEFORE any
  # site points to it, so no request reaches T while the record says old_frozen.
  # A kill between the two steps resumes here with state new_writable.
  if [ "$(hstate)" = old_frozen ]; then
    t_isolated || die "T is not isolated (G4)"
    n=$(redis_inflight_keys "$T_REDIS" "$T_ENV") || die "R3: T Redis unreadable, in-flight state UNKNOWN; not opening, state $(hstate)"
    [ "$n" = 0 ] || die "T has $n in-flight keys before opening"
    t_sql < "$SQL_DIR/sub2api-counts.sql" > "$STATE_DIR/t-open-watermark.txt"
    # N3: per-customer fields only T holds, as they are at opening (rollback compares)
    t_sql < "$SQL_DIR/t-user-fixed.sql" > "$STATE_DIR/t-open-fixed.txt"
    date -u +%FT%TZ > "$STATE_DIR/open_at"
    advance old_frozen new_writable
  fi
  [ "$(hstate)" = new_writable ] || die "handover state is $(hstate), expected old_frozen or new_writable"
  nold_writer_state new_writable || die "N-old writer state could not be set to new_writable (cutover_ro.handover_state); state $(hstate)"
  "$here/switch-site.sh" fluxgate fluxgate.sub2api
  "$here/switch-site.sh" pool pool.hardened
  wait_mode sub2api || die "sub2api mode not active"
  t_isolated after-open || die "T ports not loopback-only after opening"
  done_ open
}

# writer-check is read-only and must also work while a rollback holds the lock
if [ "$phase" = writer-check ]; then rc=0; writer_check || rc=$?; exit $rc; fi
take_lock
[ "$phase" = status ] || state_sane || die "handover state is not trustworthy (L3); refusing"
# Done = T is the writer AND the sites point to it. new_writable without
# phase.open.done means a kill between the state change and the site switch:
# only "open" (or "handover") may run then, to finish the switch.
already_done() {
  if [ "$(hstate)" = new_writable ] && isdone open; then
    log "handover already done ($(grep '^handover_id=' "$HRECORD" | cut -d= -f2)); nothing to do"; exit 2
  fi
  case "$(hstate)" in new_frozen) die "handover state is new_frozen (rollback in progress); run rollback.sh" ;; esac
}
case "$phase" in
  preflight|freeze|drain|backup|import|verify|open)
    already_done
    if [ "$(hstate)" = new_writable ] && [ "$phase" != open ]; then die "T is already the writer; only 'open' may run to finish the switch"; fi
    "p_$phase" ;;
  handover)
    already_done
    for p in preflight freeze drain backup import verify open; do
      if isdone "$p"; then log "phase $p already done, skipping"; else "p_$p"; fi
    done
    # L2: never report success from stale markers; the state must agree.
    [ "$(hstate)" = new_writable ] && isdone open || die "handover loop ended but state is $(hstate) (stale phase markers?); not complete"
    log "handover complete: only T is writable" ;;
  status)
    echo "state=$(hstate)"; cat "$HRECORD" 2>/dev/null || true; ls "$STATE_DIR" | grep '^phase\.' || true ;;
  *) die "unknown phase $phase" ;;
esac
