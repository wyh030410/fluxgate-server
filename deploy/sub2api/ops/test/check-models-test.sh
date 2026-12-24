#!/usr/bin/env bash
# Tests for ops/check-models.sh with a stub docker and curl (no database, no sub2api). Run from anywhere:
#   bash deploy/sub2api/ops/test/check-models-test.sh
# The stub database and plaza hold exactly what ops/admin-config.sh leaves: allow-lists and the plaza are the
# list in priced-models.txt, the override is the pinned file, one revoked key, proxy s-old-socks5.
# M1 the 11 launch models: check-models OK
# M2 switch-day fallback (RUNBOOK section 7): claude-sonnet-5-6 taken off priced-models.txt and, by
#    admin-config.sh, off the allow-lists and the plaza; the pinned override still has its key: OK with 10
#    and one skip line for that key (M2b: the same with claude-opus-5-6)
# M3 the same, but the plaza still lists claude-sonnet-5-6: FAIL (extra model)
# M4 the stack copy of the override differs by one byte: FAIL (sha256)
# M5 the plaza price of claude-opus-5-6 differs from the override: FAIL
# M6 an Opus card with fast_multiplier 1: FAIL
set -uo pipefail
ops=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
pass=0; failn=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; failn=$((failn + 1)); }

S=$work/stack; mkdir -p "$S/ops" "$S/pricing" "$work/bin"
cp "$ops/check-models.sh" "$ops/lib.sh" "$ops/priced-models.txt" "$ops/owner-decisions.env" "$S/ops/"
cp "$ops/../pricing/claude-flat-prices.json" "$S/pricing/"
cp "$ops/../pricing/claude-flat-prices.json" "$work/app-copy.json"
: > "$S/compose.yml"
all=$(grep -v '^#' "$ops/priced-models.txt" | grep .)

# STUB_MODELS: the allow-lists (account 1, channel 1); STUB_PLAZA: the plaza group's model list
plaza() { # model list, optional jq patch -> plaza JSON
  printf '%s\n' "$1" | grep . | jq -R . | jq -s --slurpfile f "$S/pricing/claude-flat-prices.json" '
    {code: 0, data: {groups: [{name: "fluxgate-anthropic", description: "", rate_multiplier: 0.3,
      models: map(. as $m | ($f[0][$m] // null) as $o |
        if $o then {name: $m, pricing: {input_price: $o.input_cost_per_token, output_price: $o.output_cost_per_token,
            cache_read_price: $o.cache_read_input_token_cost, cache_write_price: $o.cache_creation_input_token_cost,
            cache_write_1h_price: $o.cache_creation_input_token_cost_above_1hr, intervals: []},
          official_pricing: {input_price: $o.input_cost_per_token, output_price: $o.output_cost_per_token,
            cache_read_price: $o.cache_read_input_token_cost, cache_write_price: $o.cache_creation_input_token_cost,
            cache_write_1h_price: $o.cache_creation_input_token_cost_above_1hr}}
        else {name: $m, pricing: {input_price: 0.000001, output_price: 0.000005, intervals: []},
          official_pricing: {input_price: 0.000001, output_price: 0.000005}} end)}]}}' | jq -c "${2:-.}"
}

cat > "$work/bin/docker" <<'STUB'
#!/usr/bin/env bash
# docker compose ... exec -T <service> <cmd...>
args=("$@"); svc=; i=0
while [ $i -lt ${#args[@]} ]; do [ "${args[$i]}" = -T ] && { svc=${args[$((i+1))]}; rest=("${args[@]:$((i+2))}"); break; }; i=$((i+1)); done
case "$svc" in
  sub2api)
    case "${rest[0]}" in
      env) echo "PRICING_OVERRIDE_FILE=/etc/sub2api/pricing/claude-flat-prices.json" ;;
      sha256sum) sha256sum "$STUB_APP_COPY" | sed "s|$STUB_APP_COPY|${rest[1]}|" ;;
    esac; exit 0 ;;
  postgres) sql=${rest[-1]} ;;
  *) exit 1 ;;
esac
models() { printf '%s\n' "$STUB_MODELS"; }
case "$sql" in
  "select id from accounts where"*) echo 1 ;;
  *"jsonb_object_keys(coalesce(credentials->'model_mapping'"*|*"jsonb_each_text(coalesce(credentials->'model_mapping'"*) models ;;
  "select id from channels where status"*) echo 1 ;;
  "select jsonb_object_keys(coalesce(model_mapping, '{}'::jsonb)) from channels"*) echo anthropic ;;
  *"model_mapping->'anthropic'"*) models ;;
  "select rate_multiplier from groups"*) echo 0.3000 ;;
  "select claude_code_only, coalesce(fallback_group_id"*) echo "${STUB_CC_ONLY:-t|none}" ;;
  *overload_cooldown_settings*) echo '{"enabled":true,"cooldown_minutes":1}' ;;
  *"from groups g, jsonb_array_elements"*) echo 0 ;;
  *"from channel_model_pricing"*) echo "${STUB_FAST_CHANNEL:-0}" ;;
  *scoped_admin_api_keys*) echo 0 ;;
  *"key = 'admin_api_key'"*) echo 0 ;;
  *"from proxies where"*) echo 1 ;;
  *"from accounts a left join proxies"*) echo 0 ;;
  *) echo "stub: unexpected query: $sql" >&2; exit 1 ;;
esac
STUB
cat > "$work/bin/curl" <<'STUB'
#!/usr/bin/env bash
cat "$STUB_PLAZA_FILE"
STUB
chmod +x "$work/bin/docker" "$work/bin/curl"

run() { # list-file-lines models plaza-json -> rc; output in $work/out.log
  printf '%s\n' "$1" > "$S/ops/priced-models.txt"
  printf '%s' "$3" > "$work/plaza.json"
  PATH="$work/bin:$PATH" STUB_MODELS="$2" STUB_PLAZA_FILE="$work/plaza.json" STUB_APP_COPY="$work/app-copy.json" \
    STACK_DIR="$S" bash "$S/ops/check-models.sh" > "$work/out.log" 2>&1
}
ten=$(printf '%s\n' "$all" | grep -vx claude-sonnet-5-6)

run "$all" "$all" "$(plaza "$all")"; rc=$?
[ "$rc" = 0 ] && grep -q 'exactly the 11 priced models' "$work/out.log" && [ "$(grep -c 'are the flat prices, no intervals' "$work/out.log")" = 3 ] \
  && ok "M1 11 models: check-models OK, 3 flat-price rows" || no "M1 rc=$rc $(grep FAIL "$work/out.log" | tr '\n' ';')"

run "$ten" "$ten" "$(plaza "$ten")"; rc=$?
[ "$rc" = 0 ] && grep -q 'exactly the 10 priced models' "$work/out.log" && [ "$(grep -c 'are the flat prices, no intervals' "$work/out.log")" = 2 ] \
  && [ "$(grep -c 'claude-sonnet-5-6' "$work/out.log")" = 1 ] && grep -q '^skip price override: claude-sonnet-5-6 is in the pinned file but not in priced-models.txt' "$work/out.log" \
  && ok "M2 claude-sonnet-5-6 taken off: check-models OK with 10, one skip line for its override key" || no "M2 rc=$rc $(grep -E 'FAIL|skip' "$work/out.log" | tr '\n' ';')"
nine=$(printf '%s\n' "$all" | grep -vx claude-opus-5-6)
run "$nine" "$nine" "$(plaza "$nine")"; rc=$?
[ "$rc" = 0 ] && grep -q 'exactly the 10 priced models' "$work/out.log" && grep -q '^skip price override: claude-opus-5-6' "$work/out.log" \
  && ok "M2b claude-opus-5-6 taken off: check-models OK with 10, one skip line" || no "M2b rc=$rc $(grep -E 'FAIL|skip' "$work/out.log" | tr '\n' ';')"

run "$ten" "$ten" "$(plaza "$all")"; rc=$?
[ "$rc" = 1 ] && grep -q 'FAIL plaza group fluxgate-anthropic: extra=\[claude-sonnet-5-6\]' "$work/out.log" \
  && ok "M3 taken off the list but still in the plaza: FAIL" || no "M3 rc=$rc $(grep FAIL "$work/out.log" | tr '\n' ';')"

cp "$S/pricing/claude-flat-prices.json" "$work/keep.json"; printf ' ' >> "$S/pricing/claude-flat-prices.json"
run "$all" "$all" "$(plaza "$all")"; rc=$?
[ "$rc" = 1 ] && grep -q 'FAIL price override: .* differs from the pinned sha256' "$work/out.log" \
  && ok "M4 stack copy of the override changed: FAIL" || no "M4 rc=$rc $(grep FAIL "$work/out.log" | tr '\n' ';')"
cp "$work/keep.json" "$S/pricing/claude-flat-prices.json"

run "$all" "$all" "$(plaza "$all" '(.data.groups[0].models[] | select(.name == "claude-opus-5-6") | .pricing.input_price) = 0.000005')"; rc=$?
[ "$rc" = 1 ] && grep -q 'FAIL plaza group fluxgate-anthropic: claude-opus-5-6 differs from the override file' "$work/out.log" \
  && ok "M5 plaza price differs from the override: FAIL" || no "M5 rc=$rc $(grep FAIL "$work/out.log" | tr '\n' ';')"

STUB_FAST_CHANNEL=1 run "$all" "$all" "$(plaza "$all")"; rc=$?
[ "$rc" = 1 ] && grep -q 'FAIL fast mode' "$work/out.log" && ok "M6 Opus card with fast_multiplier 1: FAIL" || no "M6 rc=$rc"

for v in 'f|none' 't|2'; do
  STUB_CC_ONLY=$v run "$all" "$all" "$(plaza "$all")"; rc=$?
  [ "$rc" = 1 ] && grep -q "FAIL group fluxgate-anthropic: Claude Code only|fallback group is '$v'" "$work/out.log" \
    && ok "M7 Claude Code only|fallback $v: FAIL" || no "M7 $v rc=$rc"
done

echo "passed $pass, failed $failn"
[ "$failn" = 0 ]
