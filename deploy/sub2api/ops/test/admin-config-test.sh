#!/usr/bin/env bash
# Tests for ops/admin-config.sh with a stub curl (no network, no sub2api). Run from anywhere:
#   bash deploy/sub2api/ops/test/admin-config-test.sh
# C1 compliance not accepted: stops after the status GET, before any write
# C2 multiplier PENDING_OWNER: stops before any request
# C3 key file not mode 600: stops before any request
# C4 plan: reads only
# C5 apply: probes the proxy once before any write, then writes only what differs (here the
#    channel description); never creates or deletes accounts, never calls the accept endpoint;
#    the key never appears on a command line or in the output
# C6 no proxy entry s-old-socks5 and no proxy file: stops before any write
# C7 the proxy probe fails: stops before any other write (never direct)
# C8 the proxy entry falls back to direct: stops before any write
# C9 proxy created from the 0600 file (fallback none) and the file deleted; its values are never printed
# C10 no upstream account yet: exit 3 after the probe
# C11 an account whose proxy is not s-old-socks5: stops, the account is not changed
# C12 a model ID from gateway still PENDING_GATEWAY in priced-models.txt: stops before any request
# C13 claude-sonnet-5-6 taken off priced-models.txt (switch-day failure): its group card goes too,
#     the Sonnet 5 and Opus 5.6 cards stay, and the channel and account lose the model
set -uo pipefail
ops=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
pass=0; failn=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; failn=$((failn + 1)); }

mkdir -p "$work/ops" "$work/bin" "$work/resp"
cp "$ops/admin-config.sh" "$ops/priced-models.txt" "$work/ops/"
models=$(grep -v '^#' "$ops/priced-models.txt" | grep . | jq -R . | jq -sc 'map({(.): .}) | add')
key="adm_sc_test$(date +%s%N)"

# canned responses: everything already as admin-config.sh wants it, except the channel description
r() { printf '%s' "$2" > "$work/resp/$1.json"; }
r compliance-ok '{"code":0,"data":{"required":false,"acknowledgement":{"version":"v2026.06.10"}}}'
r compliance-no '{"code":0,"data":{"required":true}}'
r settings "$(jq -nc '{code: 0, data: ({registration_enabled: true, default_balance: 0, default_concurrency: 3,
  channel_monitor_hide_user_ranking: true, payment_enabled: false, subscription_enabled: false,
  model_plaza_enabled: true, model_plaza_require_auth: false, site_name: "Fluxgate",
  site_logo: "https://fluxgate.tech/brand/logo.svg?v=2", login_agreement_enabled: false, totp_enabled: false,
  step_up_enabled: false, balance_low_notify_recharge_url: "", contact_info: ""}
  + (reduce ("dingtalk email github google linuxdo oidc wechat" | split(" ")[]) as $s ({};
      .["auth_source_default_\($s)_balance"] = 0 | .["auth_source_default_\($s)_concurrency"] = 3)))}')"
r cooldown '{"code":0,"data":{"enabled":true,"cooldown_minutes":1}}'
r groups-all '{"code":0,"data":[{"id":1,"name":"default"},{"id":3,"name":"fluxgate-anthropic"}]}'
r group-3 '{"code":0,"data":{"id":3,"name":"fluxgate-anthropic","description":"","platform":"anthropic","rate_multiplier":0.5,"claude_code_only":false,"subscription_type":"standard","long_context_pricing_enabled":true,"model_pricing":[{"platform":"anthropic","models":["claude-sonnet-5"],"billing_mode":"token","input_price":2e-6,"output_price":1e-5,"cache_read_price":2e-7,"cache_write_price":2.5e-6,"cache_write_1h_price":4e-6},{"platform":"anthropic","models":["claude-opus-5-6"],"billing_mode":"token","input_price":4e-6,"output_price":2e-5,"cache_read_price":2e-7,"cache_write_price":5e-6,"cache_write_1h_price":8e-6},{"platform":"anthropic","models":["claude-sonnet-5-6"],"billing_mode":"token","input_price":2e-6,"output_price":1e-5,"cache_read_price":1e-7,"cache_write_price":2.5e-6,"cache_write_1h_price":4e-6}]}}'
r channels '{"code":0,"data":{"items":[{"id":1,"name":"fluxgate-anthropic-standard"}]}}'
r channel-1 "$(jq -nc --argjson m "$models" '{code: 0, data: {id: 1, name: "fluxgate-anthropic-standard", description: "old text", status: "active",
  group_ids: [3], model_mapping: {anthropic: $m}, billing_model_source: "requested", restrict_models: false,
  model_pricing: [{platform: "anthropic", models: ["claude-sonnet-4-5-20250929"], billing_mode: "token",
    input_price: 0.000003, output_price: 0.000015, cache_read_price: 0.0000003, cache_write_price: 0.00000375, cache_write_1h_price: 0.000006,
    intervals: [
      {min_tokens: 0, max_tokens: 200000, tier_label: "<=200K", input_price: 0.000003, output_price: 0.000015, cache_read_price: 0.0000003, cache_write_price: 0.00000375, cache_write_1h_price: 0.000006, sort_order: 0},
      {min_tokens: 200000, max_tokens: null, tier_label: ">200K", input_price: 0.000006, output_price: 0.0000225, cache_read_price: 0.0000006, cache_write_price: 0.0000075, cache_write_1h_price: 0.000012, sort_order: 1}]}]}}')"
r accounts '{"code":0,"data":{"items":[{"id":7,"platform":"anthropic","status":"active"}]}}'
r accounts-none '{"code":0,"data":{"items":[]}}'
r account-7-direct "$(jq -nc --argjson m "$models" '{code: 0, data: {id: 7, platform: "anthropic", status: "active", group_ids: [3],
  proxy_id: null, credentials: {model_mapping: $m, expires_at: 1}}}')"
r account-7 "$(jq -nc --argjson m "$models" '{code: 0, data: {id: 7, platform: "anthropic", status: "active", group_ids: [3],
  proxy_id: 5, credentials: {model_mapping: $m, expires_at: 1}}}')"
r proxies-ok '{"code":0,"data":[{"id":5,"name":"s-old-socks5","status":"active","fallback_mode":"none"}]}'
r proxies-direct '{"code":0,"data":[{"id":5,"name":"s-old-socks5","status":"active","fallback_mode":"direct"}]}'
r proxies-none '{"code":0,"data":[]}'
r probe-ok '{"code":0,"data":{"success":true,"latency_ms":42,"ip_address":"192.0.2.77"}}'
r probe-bad '{"code":0,"data":{"success":false,"message":"dial failed"}}'
r write-ok '{"code":0,"data":{}}'

# stub curl: logs "METHOD path" and argv, answers from the canned files
cat > "$work/bin/curl" <<'STUB'
#!/usr/bin/env bash
cfg=$(cat); method=GET; out=; url=; prev=
for a in "$@"; do
  case "$prev" in -X) method=$a ;; -o) out=$a ;; esac
  prev=$a; url=$a
done
printf '%s\n' "$*" >> "$STUB_DIR/argv.log"
printf '%s\n' "$cfg" | grep -q '^header = "x-api-key: adm_sc_' || { echo 401 > /dev/null; printf 401; exit 0; }
path=${url#http://stub}; path=${path%%\?*}
echo "$method $path" >> "$STUB_DIR/calls.log"
R=$STUB_DIR/resp
case "$method $path" in
  "GET /api/v1/admin/compliance") f=$R/$STUB_COMPLIANCE.json ;;
  "GET /api/v1/admin/settings") f=$R/settings.json ;;
  "GET /api/v1/admin/settings/overload-cooldown") f=$R/cooldown.json ;;
  "GET /api/v1/admin/groups/all") f=$R/groups-all.json ;;
  "GET /api/v1/admin/groups/3") f=$R/group-3.json ;;
  "GET /api/v1/admin/channels") f=$R/channels.json ;;
  "GET /api/v1/admin/channels/1") f=$R/channel-1.json ;;
  "GET /api/v1/admin/accounts") f=$R/${STUB_ACCOUNTS:-accounts}.json ;;
  "GET /api/v1/admin/proxies/all") f=$R/${STUB_PROXIES:-proxies-ok}.json
    [ -f "$STUB_DIR/created" ] && f=$R/proxies-ok.json ;;
  "POST /api/v1/admin/proxies") for x in "$@"; do case $x in @*) cp "${x#@}" "$STUB_DIR/proxy-body.json" ;; esac; done
    touch "$STUB_DIR/created"; f=$R/write-ok.json ;;
  "POST /api/v1/admin/proxies/5/test") f=$R/${STUB_PROBE:-probe-ok}.json ;;
  "GET /api/v1/admin/accounts/7") f=$R/${STUB_ACCOUNT7:-account-7}.json ;;
  "PUT /api/v1/admin/groups/3") for x in "$@"; do case $x in @*) cp "${x#@}" "$STUB_DIR/group-body.json" ;; esac; done
    f=$R/write-ok.json ;;
  PUT*|POST*) f=$R/write-ok.json ;;
  *) printf 404; exit 0 ;;
esac
cp "$f" "$out"; printf 200
STUB
chmod +x "$work/bin/curl"

run() { # mode rate compliance keymode -> rc; calls in $work/calls.log
  : > "$work/calls.log"; : > "$work/argv.log"; rm -f "$work/created" "$work/proxy-body.json"
  printf 'GROUP_RATE_MULTIPLIER=%s\n' "$2" > "$work/ops/owner-decisions.env"
  printf '%s\n' "$key" > "$work/key"; chmod "$4" "$work/key"
  PATH="$work/bin:$PATH" STUB_DIR="$work" STUB_COMPLIANCE="$3" SUB2API_URL=http://stub ADMIN_KEY_FILE="$work/key" \
    PROXY_FILE="${PROXYFILE:-$work/no-proxy-file}" TMPDIR="$work" bash "$work/ops/admin-config.sh" "$1" > "$work/out.log" 2>&1
}
writes() { grep -vc '^GET ' "$work/calls.log"; }

run apply 0.5 compliance-no 600; rc=$?
if [ "$rc" != 0 ] && [ "$(cat "$work/calls.log")" = "GET /api/v1/admin/compliance" ] && grep -q 'not accepted' "$work/out.log"; then
  ok "C1 compliance not accepted: stops after the status GET, no write"
else no "C1 rc=$rc calls=[$(tr '\n' ';' < "$work/calls.log")]"; fi

run apply PENDING_OWNER compliance-ok 600; rc=$?
[ "$rc" != 0 ] && [ ! -s "$work/calls.log" ] && ok "C2 PENDING_OWNER: stops before any request" || no "C2 rc=$rc calls=$(wc -l < "$work/calls.log")"

run apply 0.5 compliance-ok 644; rc=$?
[ "$rc" != 0 ] && [ ! -s "$work/calls.log" ] && ok "C3 key file mode 644: stops before any request" || no "C3 rc=$rc calls=$(wc -l < "$work/calls.log")"

run plan 0.5 compliance-ok 600; rc=$?
[ "$rc" = 0 ] && [ "$(writes)" = 0 ] && grep -q 'channel fluxgate-anthropic-standard (id 1): description' "$work/out.log" \
  && ok "C4 plan: reads only, reports the channel description" || no "C4 rc=$rc writes=$(writes) $(tail -3 "$work/out.log" | tr '\n' ';')"

run apply 0.5 compliance-ok 600; rc=$?
w=$(grep -v '^GET ' "$work/calls.log" | tr '\n' ';')
if [ "$rc" = 0 ] && [ "$w" = "POST /api/v1/admin/proxies/5/test;PUT /api/v1/admin/channels/1;" ]; then ok "C5 apply: one proxy probe first, then only the channel"
else no "C5 rc=$rc writes=[$w] $(tail -3 "$work/out.log" | tr '\n' ';')"; fi
grep -Eq 'compliance/accept|POST /api/v1/admin/accounts|^DELETE' "$work/calls.log" && no "C5 forbidden call" || ok "C5 no accept, no account create, no delete"
grep -qF "$key" "$work/argv.log" && no "C5 the key appeared on a curl command line" || ok "C5 the key never appears on a command line"
grep -qF "$key" "$work/out.log" && no "C5 the key appeared in the output" || ok "C5 the key never appears in the output"
grep -q '192.0.2.77' "$work/out.log" && no "C5 the probe's egress address was printed" || ok "C5 the probe's egress address is not printed"

STUB_PROXIES=proxies-none run apply 0.5 compliance-ok 600; rc=$?
[ "$rc" = 1 ] && [ "$(writes)" = 0 ] && ok "C6 no proxy entry and no file: stops before any write" || no "C6 rc=$rc writes=$(writes)"

STUB_PROBE=probe-bad run apply 0.5 compliance-ok 600; rc=$?
[ "$rc" = 1 ] && [ "$(grep -v '^GET ' "$work/calls.log" | tr '\n' ';')" = "POST /api/v1/admin/proxies/5/test;" ] && grep -q 'do not switch the account to direct' "$work/out.log" \
  && ok "C7 probe failure: stops before any other write" || no "C7 rc=$rc $(grep -v '^GET' "$work/calls.log" | tr '\n' ';')"

STUB_PROXIES=proxies-direct run apply 0.5 compliance-ok 600; rc=$?
[ "$rc" = 1 ] && [ "$(writes)" = 0 ] && ok "C8 proxy falling back to direct: stops before any write" || no "C8 rc=$rc writes=$(writes)"

secret="pw-$(date +%s%N)"
jq -n --arg p "$secret" '{protocol: "socks5", host: "proxy.invalid", port: 54321, username: "u-test", password: $p}' > "$work/pf.json"; chmod 600 "$work/pf.json"
PROXYFILE="$work/pf.json" STUB_PROXIES=proxies-none run apply 0.5 compliance-ok 600; rc=$?
if [ "$rc" = 0 ] && grep -qx 'POST /api/v1/admin/proxies' "$work/calls.log" && jq -e '.name == "s-old-socks5" and .fallback_mode == "none"' "$work/proxy-body.json" > /dev/null; then
  ok "C9 proxy created from the file as s-old-socks5, fallback none"; else no "C9 rc=$rc $(tail -2 "$work/out.log" | tr '\n' ';')"; fi
grep -qE "$secret|proxy.invalid|u-test" "$work/out.log" "$work/argv.log" && no "C9 proxy file values printed or on a command line" || ok "C9 proxy file values never printed or on a command line"
[ ! -e "$work/pf.json" ] && ok "C9 the proxy file is deleted once the entry exists" || no "C9 the proxy file is still there"

STUB_ACCOUNTS=accounts-none run apply 0.5 compliance-ok 600; rc=$?
[ "$rc" = 3 ] && grep -q 'proxies/5/test' "$work/calls.log" && ok "C10 no account yet: exit 3 after the probe" || no "C10 rc=$rc"

STUB_ACCOUNT7=account-7-direct run apply 0.5 compliance-ok 600; rc=$?
[ "$rc" = 1 ] && ! grep -q '^PUT /api/v1/admin/accounts' "$work/calls.log" && grep -q 'may have gone direct' "$work/out.log" \
  && ok "C11 account not on s-old-socks5: stops, not filled in" || no "C11 rc=$rc $(tail -1 "$work/out.log")"

cp "$work/ops/priced-models.txt" "$work/pm.keep"; echo PENDING_GATEWAY_TEST_ID >> "$work/ops/priced-models.txt"
run apply 0.5 compliance-ok 600; rc=$?
[ "$rc" = 1 ] && [ ! -s "$work/calls.log" ] && grep -q 'still PENDING_GATEWAY' "$work/out.log" \
  && ok "C12 PENDING_GATEWAY model: stops before any request" || no "C12 rc=$rc calls=$(wc -l < "$work/calls.log")"
cp "$work/pm.keep" "$work/ops/priced-models.txt"

grep -vx 'claude-sonnet-5-6' "$work/pm.keep" > "$work/ops/priced-models.txt"
run apply 0.5 compliance-ok 600; rc=$?
w=$(grep -v '^GET ' "$work/calls.log" | tr '\n' ';')
if [ "$rc" = 0 ] && [ "$w" = "POST /api/v1/admin/proxies/5/test;PUT /api/v1/admin/groups/3;PUT /api/v1/admin/channels/1;PUT /api/v1/admin/accounts/7;" ] &&
   jq -e '[.model_pricing[].models[]] == ["claude-sonnet-5", "claude-opus-5-6"]' "$work/group-body.json" > /dev/null; then
  ok "C13 model taken off the list: its card, channel entry and account entry go; the other cards stay"
else no "C13 rc=$rc writes=[$w] cards=$(jq -c '[.model_pricing[]?.models[]]' "$work/group-body.json" 2>/dev/null)"; fi
cp "$work/pm.keep" "$work/ops/priced-models.txt"

echo "passed $pass, failed $failn"
[ "$failn" = 0 ]
