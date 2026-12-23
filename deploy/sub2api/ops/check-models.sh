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
