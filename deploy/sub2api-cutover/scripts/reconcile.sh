#!/usr/bin/env bash
# Counts-and-totals reconciliation, independent of the importer (security C6).
# Prints only counts and sums, never rows. Per-user and per-key comparison is
# gateway's reconcile() on the importer's own output (README §5.3); this script
# is the release-side cross-check.
#   reconcile.sh <label>
set -Eeuo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
label=${1:?label}
newapi_sql < "$SQL_DIR/newapi-counts.sql" > "$STATE_DIR/reconcile-$label-newapi.txt"
sub2api_sql < "$SQL_DIR/sub2api-counts.sql" > "$STATE_DIR/reconcile-$label-sub2api.txt"
v() { awk -F'|' -v k="$2" '$1==k{print $2}' "$1"; }
n="$STATE_DIR/reconcile-$label-newapi.txt"; s="$STATE_DIR/reconcile-$label-sub2api.txt"
pre_users=${PRE_SUB2API_USERS:-1}            # sub2api users that existed before import (admin)
pre_keys=${PRE_SUB2API_KEYS:-1}
pre_balance=${PRE_SUB2API_BALANCE:-0}
fail=0
check() { if [ "$2" = "$3" ]; then echo "OK   $1: $2"; else echo "FAIL $1: expected $2, got $3"; fail=1; fi; }
check "users imported" "$(v "$n" users.total)" "$(( $(v "$s" users.total) - pre_users ))"
live_keys=$(awk -F'|' '$1 ~ /^tokens.status\.[0-9]+$/ {s+=$2} END{print s+0}' "$n")
s_keys=$(awk -F'|' '$1 ~ /^api_keys.status\./ && $1 !~ /deleted/ {s+=$2} END{print s+0}' "$s")
check "live keys imported" "$live_keys" "$(( s_keys - pre_keys ))"
# balance: new-api quota / 500000 = USD; sub2api balance is NUMERIC USD
exp_usd=$(awk -v q="$(v "$n" users.sum_quota)" 'BEGIN{printf "%.8f", q/500000}')
got_usd=$(awk -v b="$(v "$s" users.sum_balance)" -v p="$pre_balance" 'BEGIN{printf "%.8f", b-p}')
check "balance USD (sum)" "$exp_usd" "$got_usd"
check "negative balances" 0 "$(v "$s" users.negative_balance)"
[ "$fail" = 0 ] || die "reconciliation $label failed"
log "reconciliation $label passed"
