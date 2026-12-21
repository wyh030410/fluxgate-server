#!/usr/bin/env bash
# Prove that new-api has no unwritten business state, then seal it.
# Preconditions: fluxgate.tech is in maintenance mode (no new requests reach
# new-api). Evidence, in order, all recorded in $STATE_DIR:
#  1. HTTP drain: no established connection to new-api's port remains.
#  2. Batch flush: new-api only logs "batch update started/finished" when its
#     in-memory store has data (model/utils.go batchUpdate). The store is
#     flushed when the last "batch update finished" is later than the end of
#     the last request, and no "started" is left without a "finished".
#     Stopping or killing the process is NOT a flush: main.go shuts the HTTP
#     server down and exits without calling batchUpdate (see REHEARSAL.md,
#     experiment B, which loses the pending deltas).
#  3. DB watermark is identical across two reads taken after (2).
#  4. Seal: restart policy off, container stopped (kept, not removed).
set -Eeuo pipefail
. "$(dirname "$0")/lib.sh"
wait_mode maintenance || die "site is not in maintenance mode"
# Re-run after an interruption (security G5: kill and re-run must converge).
# The container is only ever stopped below, after the flush proof; if it is
# already sealed, the sealed watermark must still hold and nothing else is done.
if ! running "$NEWAPI_CTR" && [ "$($DOCKER inspect -f '{{.HostConfig.RestartPolicy.Name}}' "$NEWAPI_CTR")" = no ]; then
  if [ -s "$STATE_DIR/newapi-sealed.txt" ]; then
    diff <(grep -vE '^(table\|quota_data\||quota_data\.)' "$STATE_DIR/newapi-sealed.txt") \
         <(newapi_sql < "$SQL_DIR/newapi-counts.sql" | grep -vE '^(table\|quota_data\||quota_data\.)') >/dev/null \
      || die "N-old is stopped but differs from its sealed watermark"
    log "N-old already sealed; sealed watermark verified"; exit 0
  fi
  [ -s "$STATE_DIR/newapi-watermark-2.txt" ] || die "N-old is stopped without a flush proof; investigate before continuing"
  newapi_sql < "$SQL_DIR/newapi-counts.sql" > "$STATE_DIR/newapi-sealed.txt"
  log "N-old was stopped after the flush proof; sealed watermark taken now"; exit 0
fi
deadline=$(( $(date +%s) + ${DRAIN_TIMEOUT:-660} ))
while :; do
  n=$($DOCKER exec "$NEWAPI_CTR" sh -c "cat /proc/net/tcp /proc/net/tcp6 2>/dev/null" | awk -v p=$(printf '%04X' "$NEWAPI_PORT") '$2 ~ ":"p"$" && $4=="01"' | wc -l)
  [ "$n" -eq 0 ] && break
  [ "$(date +%s)" -lt "$deadline" ] || die "HTTP drain timeout: $n connections still open"
  sleep 2
done
drained_at=$(date -u +%FT%T.%NZ)
log "drain: no open connection to new-api at $drained_at"
# Flush rule (no fixed sleep is trusted on its own):
#   flushed  <=>  (a) a "batch update started" logged after the drain is followed
#                     by "finished" (that tick took everything added before drain), or
#                 (b) more than 2 intervals + 2 s passed since the drain, the last
#                     line is not an unfinished "started", and no tick logged after
#                     the drain: at least one tick ran after the drain and found the
#                     store empty (batchUpdate() returns silently when empty).
ns() { date -d "$1" +%s%N; }
drain_ns=$(ns "$drained_at")
deadline=$(( $(date +%s) + 20 * BATCH_INTERVAL ))
while :; do
  lines=$($DOCKER logs --timestamps --since 60m "$NEWAPI_CTR" 2>&1 | grep -E 'batch update (started|finished)' || true)
  after=$(printf '%s\n' "$lines" | while read -r ts rest; do [ -n "$ts" ] && [ "$(ns "$ts")" -gt "$drain_ns" ] && printf '%s %s\n' "$ts" "$rest"; done || true)
  last=$(printf '%s\n' "$lines" | grep . | tail -1 || true)
  if printf '%s\n' "$after" | grep -q 'batch update started' && printf '%s\n' "$after" | tail -1 | grep -q 'batch update finished'; then
    log "flush: tick after drain flushed the store: $(printf '%s\n' "$after" | tail -1 | cut -d' ' -f1)"; break
  fi
  if [ -z "$after" ] && ! printf '%s' "$last" | grep -q 'batch update started' \
     && [ "$(date +%s%N)" -gt $(( drain_ns + (2 * BATCH_INTERVAL + 2) * 1000000000 )) ]; then
    log "flush: store empty (silent tick after drain); last batch line: ${last:-none}"; break
  fi
  [ "$(date +%s)" -lt "$deadline" ] || die "batch flush not observed"
  sleep 1
done
newapi_sql < "$SQL_DIR/newapi-counts.sql" > "$STATE_DIR/newapi-watermark-1.txt"
sleep $(( BATCH_INTERVAL + 1 ))
newapi_sql < "$SQL_DIR/newapi-counts.sql" > "$STATE_DIR/newapi-watermark-2.txt"
cmp -s "$STATE_DIR/newapi-watermark-1.txt" "$STATE_DIR/newapi-watermark-2.txt" || die "new-api DB still changing (see watermark-1/2)"
$DOCKER update --restart=no "$NEWAPI_CTR" >/dev/null
$DOCKER stop -t 30 "$NEWAPI_CTR" >/dev/null
test "$($DOCKER inspect -f '{{.State.Running}} {{.HostConfig.RestartPolicy.Name}}' "$NEWAPI_CTR")" = "false no" || die "new-api not sealed"
# Shutdown persists the dashboard cache (main.go SaveQuotaDataCache -> quota_data);
# the sealed watermark is therefore taken after the stop, and the difference to
# watermark-2 must be limited to quota_data (dashboard aggregates, not balances).
newapi_sql < "$SQL_DIR/newapi-counts.sql" > "$STATE_DIR/newapi-sealed.txt"
if ! diff "$STATE_DIR/newapi-watermark-2.txt" "$STATE_DIR/newapi-sealed.txt" > "$STATE_DIR/newapi-seal.diff"; then
  grep -E '^[<>]' "$STATE_DIR/newapi-seal.diff" | grep -vqE '^[<>] (table\|quota_data\||quota_data\.)' && die "stop changed more than quota_data (see newapi-seal.diff)"
fi
log "sealed: new-api stopped, restart=no; watermark $(grep -E '^logs.max_id|^users.sum_quota' "$STATE_DIR/newapi-sealed.txt" | tr '\n' ' ')"
