#!/usr/bin/env bash
# Daily summary of users with a negative balance, to the alert webhook (cron: ops/cron.example).
# Overdraft is possible by design (PLAN section 12): up to about 3 large requests in flight
# (concurrency 3) plus up to 300 s of auth-cache lag. The response is RUNBOOK section 8
# ("Negative-balance alert"). Posts user ids and balances only: no e-mail or other PII.
# Read-only (one SELECT as the backup role). No alert when nobody is negative.
#   bash ops/negative-balance.sh
set -uo pipefail
source "$(dirname "$0")/lib.sh"
rows=$("${DC[@]}" exec -T postgres psql -U sub2api_backup -d sub2api -At -F' ' -v ON_ERROR_STOP=1 -c \
  "select id, round(balance::numeric, 4), concurrency, status from users where deleted_at is null and balance < 0 order by balance limit 50") \
  || die "cannot read balances"
n=$(printf '%s' "$rows" | grep -c . || true)
total=$("${DC[@]}" exec -T postgres psql -U sub2api_backup -d sub2api -At -v ON_ERROR_STOP=1 -c \
  "select coalesce(round(sum(balance)::numeric, 4), 0) from users where deleted_at is null and balance < 0") || die "cannot read balances"
if [ "$n" -gt 0 ]; then
  list=$(printf '%s\n' "$rows" | awk '{printf "%suser %s balance %s concurrency %s status %s", (NR>1?"; ":""), $1, $2, $3, $4}')
  bash "$here/alert.sh" negative-balance DAILY "$n user(s) below zero, total $total USD: $list. Response: RUNBOOK section 8."
fi
echo "$(date -u +%FT%TZ) negative-balance: $n user(s), total $total"
