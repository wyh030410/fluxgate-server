#!/usr/bin/env bash
# Step 1 admin configuration (PLAN section 14 and section 18 step 1), applied by the worker
# through the sub2api 0.2.31 admin API after the owner has done the in-person part.
#   sudo bash ops/admin-config.sh plan     read only: shows what apply would change
#   sudo bash ops/admin-config.sh apply    makes the changes, then prints what changed
# Then run ops/check-models.sh and the RUNBOOK section 7 rows; they verify the result.
#
# Auth: a full-access admin access key the owner created in the console (Settings > 安全与认证 >
# 管理员访问密钥), stored by the owner in a root-only 0600 file (ADMIN_KEY_FILE, default
# /root/fluxgate-step1.key; RUNBOOK section 1, step 1). It is sent as x-api-key from a curl config on
# stdin, never on the command line. Requests made with it are audited by sub2api
# (audit_logs action admin.api_key.request), so ops/admin-change-time.sql sees them.
#
# What it never does: write to the database, accept the compliance commitment (that is
# the owner's own act; PLAN section 13), touch admin keys, create or delete upstream
# accounts or send credentials (the owner enters them; account updates send the redacted
# credentials back and sub2api keeps the stored secrets), or touch any group other than
# fluxgate-anthropic (the groups default and 内测 stay as they are). It never prints the proxy's
# address, port, username or password, or the egress address the proxy test reports, and it never
# lets an account go direct: no proxy entry or a failed probe stops it (PLAN section 8).
#
# Upstream proxy s-old-socks5 (coco 2026-12-22): if an entry with that name exists (the owner typed
# it in the console) it is used as it is; otherwise it is created from PROXY_FILE (default
# /root/fluxgate-proxy.json, 0600, written only by the gated step in RUNBOOK section 1, step 1).
# Every apply probes the proxy once before any other write and stops if the probe fails. Run apply
# once before the owner adds the account (it stops with exit 3), then again after. An account
# whose proxy is not s-old-socks5 stops the run for coco to decide (its OAuth may have gone direct).
set +x              # never trace: the key passes through a command substitution
set -euo pipefail   # an API error inside a pipeline or assignment stops the script too
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
mode=${1:-}
case "$mode" in plan|apply) ;; *) echo "usage: $0 plan|apply" >&2; exit 2 ;; esac
B=${SUB2API_URL:-http://127.0.0.1:18090}
KEYF=${ADMIN_KEY_FILE:-/root/fluxgate-step1.key}
GROUP=fluxgate-anthropic
CHANNEL=fluxgate-anthropic-standard
PROXY=s-old-socks5
PROXYF=${PROXY_FILE:-/root/fluxgate-proxy.json}
SOURCES="dingtalk email github google linuxdo oidc wechat"
[ -f "$KEYF" ] || { echo "no key file $KEYF (RUNBOOK section 1, step 1)" >&2; exit 1; }
[ "$(stat -c '%a %u' "$KEYF")" = "600 $(id -u)" ] || { echo "$KEYF must be mode 600 and owned by the user running this (root under sudo)" >&2; exit 1; }
grep -q '^adm_sc_' "$KEYF" || { echo "$KEYF does not hold an admin access key (adm_sc_...)" >&2; exit 1; }
rate=$(sed -n 's/^GROUP_RATE_MULTIPLIER=//p' "$here/owner-decisions.env" | tr -d '[:space:]')
if ! printf '%s' "$rate" | grep -Eqx '[0-9]+(\.[0-9]+)?' || ! awk -v r="$rate" 'BEGIN { exit !(r + 0 > 0) }'; then
  echo "GROUP_RATE_MULTIPLIER in ops/owner-decisions.env is '${rate:-missing}': not a decided value; stopping" >&2; exit 1
fi
models=$(grep -v '^#' "$here/priced-models.txt" | grep . | jq -R . | jq -sc 'map({(.): .}) | add')
# Opus 5.6 and Sonnet 5.6 (owner 2026-12-23): IDs, prices and card form come only from gateway;
# stop before any request while a placeholder is left here or in the model list
if grep -v '^#' "$here/priced-models.txt" | grep -q PENDING_GATEWAY || grep -v '^ *#' "${BASH_SOURCE[0]}" | grep -q 'PENDING_GATEWAY_[A-Z_0-9]*"'; then
  echo "a model ID or price from gateway is still PENDING_GATEWAY (priced-models.txt or the price cards here); stopping" >&2; exit 1
fi
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT; trap 'exit 129' HUP INT TERM   # the proxy list holds credentials

api() { # method path [body-file] -> response on stdout; exits on HTTP or API error
  local out="$work/resp" code
  code=$(printf 'header = "x-api-key: %s"\n' "$(head -1 "$KEYF")" |
    curl -s -m 30 -K - -o "$out" -w '%{http_code}' -X "$1" -H 'Content-Type: application/json' ${3:+--data-binary @"$3"} "$B$2")
  if [ "$code" != 200 ] || [ "$(jq -r '.code // 0' "$out" 2>/dev/null)" != 0 ]; then
    echo "FAILED $1 $2: HTTP $code $(jq -c '{code, message}' "$out" 2>/dev/null)" >&2; exit 1
  fi
  cat "$out"
}
write() { # method path body-file label
  if [ "$mode" = plan ]; then echo "plan: would $1 $2 ($4)"; else api "$1" "$2" "$3" > /dev/null && echo "done: $1 $2 ($4)"; fi
}
changed() { # label before after: prints the top-level fields that differ; false if none
  local d; d=$(jq -rn --argjson a "$2" --argjson b "$3" '[$b | to_entries[] | select(.value != $a[.key]) | .key] | join(", ")')
  echo "$1: ${d:-no change}"; [ -n "$d" ]
}

# 0. the key works and its creator (the owner's admin) has accepted the commitment
api GET /api/v1/admin/compliance > "$work/c.json"
jq -e '.data.required == false and .data.acknowledgement != null' "$work/c.json" > /dev/null || { echo "the owner has not accepted the compliance commitment; stopping (only the owner can)" >&2; exit 1; }
echo "ok: compliance accepted by the key's creator"

# 1. the upstream proxy s-old-socks5 (row 7, PLAN section 8): use the owner's entry, or create it
# from the root-only file; fallback_mode none, so a proxy failure never falls back to direct.
api GET /api/v1/admin/proxies/all > "$work/p.all"
pid=$(jq -r --arg n "$PROXY" '[.data | (if type == "object" then .items else . end)[] | select(.name == $n)] | if length == 1 then .[0].id elif length == 0 then "" else "many" end' "$work/p.all")
[ "$pid" = many ] && { echo "more than one proxy named $PROXY; stopping" >&2; exit 1; }
if [ -n "$pid" ]; then
  jq -e --argjson i "$pid" '.data | (if type == "object" then .items else . end)[] | select(.id == $i) | .status == "active" and ((.fallback_mode // "none") == "none")' "$work/p.all" > /dev/null ||
    { echo "proxy $PROXY (id $pid) is not active with fallback none; fix it in the console; stopping" >&2; exit 1; }
  echo "proxy $PROXY: exists (id $pid), used as it is"
elif [ -f "$PROXYF" ]; then
  [ "$(stat -c '%a %u' "$PROXYF")" = "600 $(id -u)" ] || { echo "$PROXYF must be mode 600 and owned by the user running this" >&2; exit 1; }
  ( umask 077; jq --arg n "$PROXY" '{name: $n, protocol, host, port: (.port | tonumber), username, password, fallback_mode: "none"}' "$PROXYF" > "$work/p.put" 2>/dev/null ) ||
    { echo "$PROXYF is not the expected JSON; stopping" >&2; exit 1; }
  echo "proxy $PROXY: missing, will be created from $PROXYF"
  write POST /api/v1/admin/proxies "$work/p.put" "create proxy $PROXY"
  rm -f "$work/p.put"
  if [ "$mode" = apply ]; then
    api GET /api/v1/admin/proxies/all > "$work/p.all"
    pid=$(jq -r --arg n "$PROXY" '.data | (if type == "object" then .items else . end)[] | select(.name == $n) | .id' "$work/p.all")
    [ -n "$pid" ] || { echo "proxy $PROXY not found after creating it" >&2; exit 1; }
    rm -f "$PROXYF" && echo "deleted $PROXYF"
  fi
else
  echo "no proxy entry $PROXY and no $PROXYF: the owner creates the entry in the console (OWNER-GUIDE A), or the gated copy runs (RUNBOOK section 1, step 1); stopping" >&2; exit 1
fi
# one probe through the proxy before any other write; on failure stop, never go direct
if [ "$mode" = apply ]; then
  echo '{}' > "$work/empty"
  api POST "/api/v1/admin/proxies/${pid:?}/test" "$work/empty" > "$work/p.test"
  if jq -e '.data.success == true' "$work/p.test" > /dev/null; then echo "proxy $PROXY probe: ok ($(jq -r '.data.latency_ms // "?"' "$work/p.test") ms)"
  else echo "proxy $PROXY probe FAILED: stopping; report it, do not switch the account to direct egress" >&2; exit 1; fi
else echo "plan: would probe proxy $PROXY once (apply only)"; fi

# 2. settings (PLAN section 14 rows 1-5, 9, 11, 13, 14, 16): GET, change only these, PUT back
api GET /api/v1/admin/settings | jq '.data' > "$work/s.before"
jq --arg src "$SOURCES" --arg contact "${CONTACT_INFO-__keep__}" '
  .registration_enabled = true | .default_balance = 0 | .default_concurrency = 3
  | reduce ($src | split(" ")[]) as $s (.; .["auth_source_default_\($s)_balance"] = 0 | .["auth_source_default_\($s)_concurrency"] = 3)
  | .channel_monitor_hide_user_ranking = true | .payment_enabled = false | .subscription_enabled = false
  | .model_plaza_enabled = true | .model_plaza_require_auth = false
  | .site_name = "Fluxgate" | .site_logo = "https://fluxgate.tech/brand/logo.svg?v=2"
  | .login_agreement_enabled = false | .totp_enabled = false | .step_up_enabled = false
  | (if .balance_low_notify_recharge_url == "/purchase" then .balance_low_notify_recharge_url = "" else . end)
  | (if $contact == "__keep__" then . else .contact_info = $contact end)' "$work/s.before" > "$work/s.put"
changed "settings" "$(cat "$work/s.before")" "$(cat "$work/s.put")" && write PUT /api/v1/admin/settings "$work/s.put" "settings"

# 3. overload cooldown G2 (row 17): enabled, 1 minute
api GET /api/v1/admin/settings/overload-cooldown | jq -c '.data' > "$work/oc.before"
echo '{"enabled":true,"cooldown_minutes":1}' > "$work/oc.put"
echo "overload cooldown: $(cat "$work/oc.before") -> enabled, 1 minute"
jq -e '.enabled == true and .cooldown_minutes == 1' "$work/oc.before" > /dev/null || write PUT /api/v1/admin/settings/overload-cooldown "$work/oc.put" "overload cooldown"

# 4. the sold group (row 6): rate from ops/owner-decisions.env, empty description, the Sonnet 5,
# Opus 5.6 and Sonnet 5.6 cards (PLAN section 11; the last two wait for gateway's values)
gfields=$(jq -nc --argjson r "$rate" '{description: "", platform: "anthropic", rate_multiplier: $r, claude_code_only: false,
  subscription_type: "standard", long_context_pricing_enabled: true,
  model_pricing: [{platform: "anthropic", models: ["claude-sonnet-5"], billing_mode: "token",
    input_price: 0.000002, output_price: 0.00001, cache_read_price: 0.0000002, cache_write_price: 0.0000025, cache_write_1h_price: 0.000004},
   {platform: "anthropic", models: ["PENDING_GATEWAY_OPUS_5_6_ID"], billing_mode: "token",
    input_price: "PENDING_GATEWAY_PRICE", output_price: "PENDING_GATEWAY_PRICE", cache_read_price: "PENDING_GATEWAY_PRICE", cache_write_price: "PENDING_GATEWAY_PRICE", cache_write_1h_price: "PENDING_GATEWAY_PRICE"},
   {platform: "anthropic", models: ["PENDING_GATEWAY_SONNET_5_6_ID"], billing_mode: "token",
    input_price: "PENDING_GATEWAY_PRICE", output_price: "PENDING_GATEWAY_PRICE", cache_read_price: "PENDING_GATEWAY_PRICE", cache_write_price: "PENDING_GATEWAY_PRICE", cache_write_1h_price: "PENDING_GATEWAY_PRICE"}]}' |
  # a card whose model is not in priced-models.txt is left out: taking a model off the list on switch
  # day (RUNBOOK section 7, real upstream row) also takes its card off the group
  jq -c --argjson m "$models" '.model_pricing |= map(select(all(.models[]; . as $x | $m | has($x))))')
api GET /api/v1/admin/groups/all > "$work/g.all"
gid=$(jq -r --arg n "$GROUP" '[.data | (if type == "object" then .items else . end)[] | select(.name == $n)] | if length == 1 then .[0].id elif length == 0 then "" else "many" end' "$work/g.all")
[ "$gid" = many ] && { echo "more than one group named $GROUP; stopping" >&2; exit 1; }
if [ -z "$gid" ]; then
  jq -n --arg n "$GROUP" --argjson f "$gfields" '$f + {name: $n}' > "$work/g.put"
  echo "group $GROUP: missing, will be created"
  write POST /api/v1/admin/groups "$work/g.put" "create group $GROUP"
  if [ "$mode" = apply ]; then
    api GET /api/v1/admin/groups/all > "$work/g.all"
    gid=$(jq -r --arg n "$GROUP" '.data | (if type == "object" then .items else . end)[] | select(.name == $n) | .id' "$work/g.all")
    [ -n "$gid" ] || { echo "group $GROUP not found after creating it" >&2; exit 1; }
  fi
else
  api GET "/api/v1/admin/groups/$gid" | jq '.data' > "$work/g.before"
  jq --argjson f "$gfields" '. + $f' "$work/g.before" > "$work/g.put"
  changed "group $GROUP (id $gid)" "$(jq -c '{description, platform, rate_multiplier, claude_code_only, subscription_type, long_context_pricing_enabled, model_pricing: [.model_pricing[]? | {platform, models, billing_mode, input_price, output_price, cache_read_price, cache_write_price, cache_write_1h_price}]}' "$work/g.before")" "$gfields" &&
  write PUT "/api/v1/admin/groups/$gid" "$work/g.put" "group $GROUP"
fi

# 5. the channel (row 8): the 11 models, linked to the group, Sonnet 4.5 interval card (section 11)
cfields() { jq -nc --argjson g "${1:-0}" --argjson m "$models" '{description: "", status: "active", group_ids: [$g],
  model_mapping: {anthropic: $m}, billing_model_source: "requested", restrict_models: false,
  model_pricing: [{platform: "anthropic", models: ["claude-sonnet-4-5-20250929"], billing_mode: "token",
    input_price: 0.000003, output_price: 0.000015, cache_read_price: 0.0000003, cache_write_price: 0.00000375, cache_write_1h_price: 0.000006,
    intervals: [
      {min_tokens: 0, max_tokens: 200000, tier_label: "<=200K", input_price: 0.000003, output_price: 0.000015, cache_read_price: 0.0000003, cache_write_price: 0.00000375, cache_write_1h_price: 0.000006, sort_order: 0},
      {min_tokens: 200000, max_tokens: null, tier_label: ">200K", input_price: 0.000006, output_price: 0.0000225, cache_read_price: 0.0000006, cache_write_price: 0.0000075, cache_write_1h_price: 0.000012, sort_order: 1}]}]}'; }
api GET '/api/v1/admin/channels?page=1&page_size=100' > "$work/ch.all"
cid=$(jq -r --arg n "$CHANNEL" '[.data | (if type == "object" then .items else . end)[] | select(.name == $n)] | if length == 1 then .[0].id elif length == 0 then "" else "many" end' "$work/ch.all")
[ "$cid" = many ] && { echo "more than one channel named $CHANNEL; stopping" >&2; exit 1; }
if [ -z "$cid" ]; then
  jq -n --arg n "$CHANNEL" --argjson f "$(cfields "$gid")" '$f + {name: $n}' > "$work/ch.put"
  echo "channel $CHANNEL: missing, will be created"
  write POST /api/v1/admin/channels "$work/ch.put" "create channel $CHANNEL"
else
  cfields "$gid" > "$work/ch.put"
  api GET "/api/v1/admin/channels/$cid" > "$work/ch.before"
  changed "channel $CHANNEL (id $cid)" "$(jq -c '.data | {description, status, group_ids, model_mapping, billing_model_source, restrict_models, model_pricing: [.model_pricing[]? | {platform, models, billing_mode, input_price, output_price, cache_read_price, cache_write_price, cache_write_1h_price, intervals: [.intervals[]? | {min_tokens, max_tokens, tier_label, input_price, output_price, cache_read_price, cache_write_price, cache_write_1h_price, sort_order}]}]}' "$work/ch.before")" "$(cat "$work/ch.put")" &&
  write PUT "/api/v1/admin/channels/$cid" "$work/ch.put" "channel $CHANNEL"
fi

# 6. the upstream account(s) the owner entered (row 7): only this group, the 11-model allow-list,
# proxy s-old-socks5.
# The response has the secrets removed; sending the rest back keeps the stored secrets
# (service.MergePreservingSensitiveCreds), so no credential passes through this script.
api GET '/api/v1/admin/accounts?page=1&page_size=100&platform=anthropic' > "$work/a.all"
accts=$(jq -r '.data | (if type == "object" then .items else . end)[] | select(.platform == "anthropic" and .status == "active") | .id' "$work/a.all")
if [ -z "$accts" ]; then
  echo "no active anthropic upstream account yet: the owner adds it now with proxy $PROXY, then run apply again" >&2; exit 3
fi
p=${pid:-0}; [ "$mode" = apply ] && p=${pid:?}
for a in $accts; do
  api GET "/api/v1/admin/accounts/$a" | jq '.data' > "$work/a.before"
  # the owner picks s-old-socks5 when adding the account; anything else means its OAuth may have
  # gone direct: stop for coco, never fill it in silently
  if [ -n "$pid" ] && ! jq -e --argjson p "$pid" '.proxy_id == $p' "$work/a.before" > /dev/null; then
    echo "account $a uses proxy '$(jq -r '.proxy_id // "none"' "$work/a.before")', not $PROXY (id $pid): its OAuth may have gone direct; stopping, report it to coco" >&2; exit 1
  fi
  jq --argjson g "${gid:-0}" --argjson m "$models" --argjson p "$p" '{credentials: (.credentials + {model_mapping: $m}), group_ids: [$g], proxy_id: $p}' "$work/a.before" > "$work/a.put"
  changed "account $a" "$(jq -c '{model_mapping: .credentials.model_mapping, group_ids, proxy_id}' "$work/a.before")" "$(jq -c '{model_mapping: .credentials.model_mapping, group_ids, proxy_id}' "$work/a.put")" &&
  write PUT "/api/v1/admin/accounts/$a" "$work/a.put" "account $a"
done
echo "admin-config $mode finished; now run: sudo bash ops/check-models.sh"
