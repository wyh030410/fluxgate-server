#!/usr/bin/env bash
# Pre-switch check (PLAN section 18, RUNBOOK section 7): models, prices, the sold group and G2.
# Read-only: SELECTs as the backup role and one anonymous GET of the model plaza.
#   bash ops/check-models.sh [group name]     default group: fluxgate-anthropic
#   1. every active upstream account's model allow-list (credentials.model_mapping) is exactly
#      the list in ops/priced-models.txt;
#   2. every active channel's model mapping is exactly that list (per platform);
#   3. every listed model is in the plaza for the group, priced (input and output > 0), and the
#      plaza shows no other model; the 4 not-sold models (Mythos 5.2, Opus 5, Sonnet 5.5,
#      Sonnet 4.6) are therefore absent everywhere;
#   4. the sold group's description is empty (the plaza shows it to everyone);
#   5. the sold group's rate_multiplier equals GROUP_RATE_MULTIPLIER in ops/owner-decisions.env,
#      which must be a positive number (PENDING_OWNER or an invalid value fails);
#   6. the overload cooldown (G2) is set in the admin console to enabled, 1 minute: the settings
#      row overload_cooldown_settings must exist with exactly that (no row means sub2api's built-in
#      enabled-with-10-minutes value, which fails);
#   7. no admin API key is left: every access key is revoked (expired or disabled is not enough)
#      and no legacy admin_api_key is set (RUNBOOK section 1, step 1);
#   8. every active upstream account uses the proxy entry s-old-socks5, which is active with
#      fallback none, so it never goes direct (PLAN section 8). Address and credentials are not read.
#   9. the price override (PLAN section 11): pricing/claude-flat-prices.json in the stack directory
#      and the copy the app reads (PRICING_OVERRIDE_FILE) both have the sha256 pinned here; for each
#      model in it (claude-opus-5-6, claude-sonnet-5-6, claude-sonnet-5) that is on the list (one taken
#      off on switch day is skipped; its key stays in the pinned file) the plaza's official price and
#      price are exactly the file's five flat prices, with no intervals (the sale price is that times
#      the group rate checked in 5).
#  10. fast mode (gateway 2026-12-23): no Opus price card, in the sold group or in an active channel,
#      sets fast_multiplier to anything but empty or 2 (empty means the official 2x; 1 would sell
#      Opus 5.5 fast at the standard price).
# Exit 1 on any mismatch. Prints model names and counts only.
#  11. the sold group is Claude Code only (claude_code_only) and has no fallback group.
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
# 9. price override: gateway's file, byte for byte, read by the app; flat official prices in the plaza
FLAT_SHA=350ceb43de9d0f58a9ba2d9913044b8e41fdb9ccc8925b2deec4072eadee9b17
ovf="$stack/pricing/claude-flat-prices.json"
ovin=/etc/sub2api/pricing/claude-flat-prices.json
[ "$(sha256sum "$ovf" 2>/dev/null | cut -d' ' -f1)" = "$FLAT_SHA" ] && ok "price override: $ovf has the pinned sha256" || no "price override: $ovf is missing or differs from the pinned sha256"
[ "$("${DC[@]}" exec -T sub2api env 2>/dev/null | sed -n 's/^PRICING_OVERRIDE_FILE=//p' | tr -d '\r')" = "$ovin" ] && ok "price override: the app is started with PRICING_OVERRIDE_FILE=$ovin" || no "price override: the app does not have PRICING_OVERRIDE_FILE=$ovin (recreate it from compose.yml)"
[ "$("${DC[@]}" exec -T sub2api sha256sum "$ovin" 2>/dev/null | cut -d' ' -f1)" = "$FLAT_SHA" ] && ok "price override: the app's copy has the pinned sha256" || no "price override: the app's copy of $ovin is missing or differs from the pinned sha256"
if [ -f "$ovf" ]; then
  for m in $(jq -r 'keys[]' "$ovf" | grep -Fvx -f <(printf '%s\n' "$want")); do
    echo "skip price override: $m is in the pinned file but not in priced-models.txt (left off); not checked"
  done
  # only models on the list: a model taken off on switch day (RUNBOOK section 7) keeps its key in the
  # pinned file, which only sets a price and opens no route (security review of fd274b9)
  for m in $(jq -r 'keys[]' "$ovf" | grep -Fx -f <(printf '%s\n' "$want")); do
    want5=$(jq -c --arg m "$m" '.[$m] | [.input_cost_per_token, .output_cost_per_token, .cache_read_input_token_cost, .cache_creation_input_token_cost, .cache_creation_input_token_cost_above_1hr]' "$ovf")
    got=$(printf '%s' "$g" | jq -c --arg m "$m" '[.models[] | select(.name == $m)] | if length == 1 then .[0] | {o: (.official_pricing // {} | [.input_price, .output_price, .cache_read_price, .cache_write_price, .cache_write_1h_price]),
      p: (.pricing // {} | [.input_price, .output_price, .cache_read_price, .cache_write_price, .cache_write_1h_price]), i: ((.pricing.intervals // []) | length)} else null end')
    if [ "$got" = null ]; then no "plaza group $group: $m not listed exactly once"
    elif printf '%s' "$got" | jq -e --argjson w "$want5" '.o == $w and .p == $w and .i == 0' > /dev/null; then ok "plaza group $group: $m official price and price are the flat prices, no intervals"
    else no "plaza group $group: $m differs from the override file: $got, want $want5 and no intervals"; fi
  done
fi
# 10. fast mode: every Opus card leaves fast_multiplier empty or 2
fastg=$(q "select count(*) from groups g, jsonb_array_elements(case when jsonb_typeof(g.model_pricing) = 'array' then g.model_pricing else '[]'::jsonb end) c
           where g.deleted_at is null and g.name = '$group' and c->'models' @? '\$[*] ? (@ like_regex \"^claude-opus\")'
             and jsonb_typeof(c->'fast_multiplier') = 'number' and (c->>'fast_multiplier')::numeric <> 2") || fastg=err
fastc=$(q "select count(*) from channel_model_pricing p join channels ch on ch.id = p.channel_id
           where ch.status = 'active' and p.models @? '\$[*] ? (@ like_regex \"^claude-opus\")'
             and p.fast_multiplier is not null and p.fast_multiplier <> 2") || fastc=err
[ "$fastg" = 0 ] && [ "$fastc" = 0 ] && ok "fast mode: no Opus price card sets fast_multiplier other than empty or 2" || no "fast mode: Opus price cards with fast_multiplier not empty or 2: group $fastg, channels $fastc"
# 5. multiplier: owner-decisions.env, compared numerically with the group row
rate=$(sed -n 's/^GROUP_RATE_MULTIPLIER=//p' "$here/owner-decisions.env" | tr -d '[:space:]')
if ! printf '%s' "$rate" | grep -Eqx '[0-9]+(\.[0-9]+)?' || ! awk -v r="$rate" 'BEGIN { exit !(r + 0 > 0) }'; then
  no "group $group: GROUP_RATE_MULTIPLIER in ops/owner-decisions.env is '${rate:-missing}', not a positive number (owner decision pending)"
else
  got=$(q "select rate_multiplier from groups where deleted_at is null and name = '$group'") || got=
  if [ "$(printf '%s\n' "$got" | grep -c .)" != 1 ]; then no "group $group: not exactly one group row"
  elif awk -v a="$got" -v b="$rate" 'BEGIN { exit !(a + 0 == b + 0) }'; then ok "group $group: rate_multiplier $got equals owner-decisions.env ($rate)"
  else no "group $group: rate_multiplier $got differs from owner-decisions.env ($rate)"; fi
fi
# 11. Claude Code only, and no fallback group that would take the refused requests (owner 2026-12-24)
cco=$(q "select claude_code_only, coalesce(fallback_group_id::text, 'none') from groups where deleted_at is null and name = '$group'") || cco=err
[ "$cco" = 't|none' ] && ok "group $group: Claude Code only, no fallback group" || no "group $group: Claude Code only|fallback group is '$cco', want 't|none'"
# 6. overload cooldown: set in the console, never written to the database directly
cd_row=$(q "select value from settings where key = 'overload_cooldown_settings'") || cd_row=
if [ -z "$cd_row" ]; then no "overload cooldown: no settings row (built-in 10 minutes); set enabled, 1 minute in the admin console"
elif printf '%s' "$cd_row" | jq -e '.enabled == true and .cooldown_minutes == 1' >/dev/null 2>&1; then ok "overload cooldown: enabled, 1 minute"
else no "overload cooldown: $(printf '%s' "$cd_row" | jq -c '{enabled, cooldown_minutes}' 2>/dev/null || echo unreadable), want enabled, 1 minute"; fi
# 7. the step 1 key is gone (counts only; key material is never selected)
# any key not revoked fails, even if expired or disabled: those can be turned back on, and only
# a revocation shows the owner revoked it the same day (security review of f59fb59, item 4)
keys=$(q "select count(*) from scoped_admin_api_keys where revoked_at is null") || keys=err
legacy=$(q "select count(*) from settings where key = 'admin_api_key' and coalesce(value, '') <> ''") || legacy=err
[ "$keys" = 0 ] && ok "no unrevoked admin access key" || no "admin access keys not revoked: $keys (the owner revokes the step 1 key in the console)"
[ "$legacy" = 0 ] && ok "no legacy admin API key" || no "legacy admin API key set: $legacy"
# 8. upstream proxy s-old-socks5 on every active account (only names, ids and counts are selected)
px=$(q "select count(*) from proxies where deleted_at is null and name = 's-old-socks5' and status = 'active' and coalesce(fallback_mode, 'none') = 'none'") || px=err
[ "$px" = 1 ] && ok "proxy s-old-socks5: one, active, fallback none" || no "proxy s-old-socks5: $px active entries with fallback none (want 1)"
offp=$(q "select count(*) from accounts a left join proxies p on p.id = a.proxy_id and p.deleted_at is null
          where a.deleted_at is null and a.status = 'active'
            and (p.id is null or p.name <> 's-old-socks5' or p.status <> 'active' or coalesce(p.fallback_mode, 'none') <> 'none')") || offp=err
[ "$offp" = 0 ] && ok "every active upstream account uses s-old-socks5" || no "active upstream accounts not on s-old-socks5: $offp"
[ "$fail" = 0 ] && echo "check-models OK" || { echo "check-models FAILED"; exit 1; }
