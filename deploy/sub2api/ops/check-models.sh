#!/usr/bin/env bash
# Pre-switch check (PLAN section 18, RUNBOOK section 7): models, prices and the sold group.
# Read-only: SELECTs as the backup role and one anonymous GET of the model plaza.
#   bash ops/check-models.sh [group name]     default group: fluxgate-anthropic
#   1. every active upstream account's model allow-list (credentials.model_mapping) is exactly
#      the list in ops/priced-models.txt;
#   2. every active channel's model mapping is exactly that list (per platform);
#   3. every listed model is in the plaza for the group, priced (input and output > 0), and the
#      plaza shows no other model; the 4 not-sold models (Mythos 5.2, Opus 5, Sonnet 5.5,
#      Sonnet 4.6) are therefore absent everywhere;
#   4. the sold group's description is empty (the plaza shows it to everyone).
# Exit 1 on any mismatch. Prints model names and counts only.
set -uo pipefail
source "$(dirname "$0")/lib.sh"
group=${1:-fluxgate-anthropic}
want=$(grep -v '^#' "$here/priced-models.txt" | grep . | sort)
q() { "${DC[@]}" exec -T postgres psql -U sub2api_backup -d sub2api -At -v ON_ERROR_STOP=1 -c "$1"; }
fail=0; ok() { echo "ok   $*"; }; no() { echo "FAIL $*"; fail=1; }
cmp_list() { # label, actual list
  local extra missing
  extra=$(comm -23 <(printf '%s\n' "$2" | grep . | sort -u) <(printf '%s\n' "$want") | tr '\n' ' ')
  missing=$(comm -13 <(printf '%s\n' "$2" | grep . | sort -u) <(printf '%s\n' "$want") | tr '\n' ' ')
  if [ -z "$extra$missing" ]; then ok "$1: exactly the $(printf '%s\n' "$want" | wc -l) priced models"
  else no "$1: extra=[${extra% }] missing=[${missing% }]"; fi
}
accts=$(q "select id from accounts where deleted_at is null and status = 'active' order by id") || { echo "cannot read accounts" >&2; exit 1; }
[ -n "$accts" ] || no "no active upstream account"
# A mapping (source -> target): the sources must be exactly the list, every target must be in the
# list, and an empty mapping or a query error fails (security PR 50 review item 4).
chk_mapping() { # label, jsonb expression, table, id
  local src tgt bad
  src=$(q "select jsonb_object_keys(coalesce($2, '{}'::jsonb)) from $3 where id = $4") || { no "$1: query failed"; return; }
  tgt=$(q "select value from $3, jsonb_each_text(coalesce($2, '{}'::jsonb)) where id = $4") || { no "$1: query failed"; return; }
  [ -n "$src" ] || { no "$1: empty mapping"; return; }
  cmp_list "$1" "$src"
  bad=$(comm -23 <(printf '%s\n' "$tgt" | grep . | sort -u) <(printf '%s\n' "$want") | tr '\n' ' ')
  [ -z "$bad" ] && ok "$1: every target is a priced model" || no "$1: targets outside the list: ${bad% }"
}
for a in $accts; do chk_mapping "account $a allow-list" "credentials->'model_mapping'" accounts "$a"; done
chans=$(q "select id from channels where status = 'active' order by id") || { echo "cannot read channels" >&2; exit 1; }
[ -n "$chans" ] || no "no active channel"
for c in $chans; do
  plats=$(q "select jsonb_object_keys(coalesce(model_mapping, '{}'::jsonb)) from channels where id = $c") || { no "channel $c: query failed"; continue; }
  [ -n "$plats" ] || { no "channel $c: empty model mapping"; continue; }
  for p in $plats; do chk_mapping "channel $c ($p) mapping" "model_mapping->'$p'" channels "$c"; done
done
plaza=$(curl -s -m 15 http://127.0.0.1:18090/api/v1/model-plaza) || { echo "plaza not reachable" >&2; exit 1; }
g=$(printf '%s' "$plaza" | jq -c --arg g "$group" '.data.groups[] | select(.name == $g)')
[ -n "$g" ] || { no "group $group not in the plaza"; g='{"models":[]}'; }
cmp_list "plaza group $group" "$(printf '%s' "$g" | jq -r '.models[].name')"
unpriced=$(printf '%s' "$g" | jq -r '.models[] | select((.pricing.input_price // 0) <= 0 or (.pricing.output_price // 0) <= 0) | .name' | tr '\n' ' ')
[ -z "$unpriced" ] && ok "plaza group $group: every model has input and output prices" || no "plaza group $group: unpriced: $unpriced"
other=$(printf '%s' "$plaza" | jq -r --arg g "$group" '.data.groups[] | select(.name != $g) | .models[].name' | sort -u | comm -23 - <(printf '%s\n' "$want") | tr '\n' ' ')
[ -z "$other" ] && ok "no other group in the plaza offers a model outside the list" || no "other groups offer: $other"
desc=$(printf '%s' "$g" | jq -r '.description // ""')
[ -z "$desc" ] && ok "group $group: description empty" || no "group $group: description is not empty (${#desc} characters)"
[ "$fail" = 0 ] && echo "check-models OK" || { echo "check-models FAILED"; exit 1; }
