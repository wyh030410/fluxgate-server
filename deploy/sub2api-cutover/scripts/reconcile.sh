#!/usr/bin/env bash
# Release-side reconciliation after import into T, per source (security G1/G2).
# Counts and totals only, never rows. Per-user comparison is gateway's
# reconcile on the importer's own output (README §5.3); this is the cross-check.
#   reconcile.sh <label>
# Inputs: newapi-sealed.txt (N-old at seal), sold-sealed.txt (S-old at seal),
#         t-pre-import.txt (T before import); T is read now.
set -Eeuo pipefail
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
label=${1:?label}
n="$STATE_DIR/newapi-sealed.txt"; so="$STATE_DIR/sold-sealed.txt"; t0="$STATE_DIR/t-pre-import.txt"
t="$STATE_DIR/reconcile-$label-t.txt"
t_sql < "$SQL_DIR/sub2api-counts.sql" > "$t"
v() { awk -F'|' -v k="$2" '$1==k{print $2; f=1} END{if(!f) print 0}' "$1"; }
fail=0
check() { if [ "$2" = "$3" ]; then echo "OK   $1: $2"; else echo "FAIL $1: expected $2, got $3"; fail=1; fi; }
d() { awk -v a="$(v "$t" "$1")" -v b="$(v "$t0" "$1")" 'BEGIN{printf "%.8f", a-b}'; }
di() { echo $(( $(v "$t" "$1") - $(v "$t0" "$1") )); }

echo "== N-old ledger -> T (users, keys, balances)"
check "users imported (N-old not deleted)" "$(( $(v "$n" users.total) - $(v "$n" users.deleted) ))" "$(di users.total)"
live_keys=$(awk -F'|' '$1 ~ /^tokens\.status\.1$/ {s+=$2} END{print s+0}' "$n")
t_keys=$(( $(awk -F'|' '$1 ~ /^api_keys\.status\.active$/ {s+=$2} END{print s+0}' "$t") - $(awk -F'|' '$1 ~ /^api_keys\.status\.active$/ {s+=$2} END{print s+0}' "$t0") ))
check "enabled keys imported" "$live_keys" "$t_keys"
# balance: N-old (quota + aff_quota) / 500000 = USD; T balance is NUMERIC USD.
# Only the N-old ledger may raise balances: S-old's admin placeholder balance
# is not carried over (README §10), so the increase equals the N-old total.
aff=${AFF_INCLUDED:-1}
exp_usd=$(awk -v q="$(v "$n" users.sum_quota)" -v a="$(v "$n" users.sum_aff_quota)" -v f="$aff" 'BEGIN{printf "%.8f", (q + f*a)/500000}')
check "balance increase USD = N-old (quota+aff)/500000" "$exp_usd" "$(d users.sum_balance)"
check "negative balances on T" 0 "$(v "$t" users.negative_balance)"
check "frozen balance increase" "0.00000000" "$(d users.sum_frozen_balance)"
check "total_recharged increase" "0.00000000" "$(d users.sum_total_recharged)"

echo "== S-old records -> T (history only, no new charge)"
check "history usage rows imported" "$(v "$so" usage_logs.count)" "$(di usage_logs.count)"
check "usage_billing_dedup new rows" 0 "$(di usage_billing_dedup.count)"
check "usage_billing_dedup_archive new rows" 0 "$(di usage_billing_dedup_archive.count)"
check "billing_usage_entries new rows" 0 "$(di billing_usage_entries.count)"
check "user_subscriptions new rows" 0 "$(di user_subscriptions.count)"
po() { awk -F'|' '$1 ~ /^payment_orders\./ {s+=$2} END{print s+0}' "$1"; }
check "payment_orders new rows" 0 "$(( $(po "$t") - $(po "$t0") ))"
check "admins on T = S-old admins (+approved N-old: ${APPROVED_NOLD_ADMINS:-0})" "$(( $(v "$so" users.role.admin) + ${APPROVED_NOLD_ADMINS:-0} ))" "$(v "$t" users.role.admin)"
check "users_pw_backup absent on T (excluded)" false "$(v "$t" tables.users_pw_backup)"
[ "$fail" = 0 ] || die "reconciliation $label failed"
log "reconciliation $label passed"
