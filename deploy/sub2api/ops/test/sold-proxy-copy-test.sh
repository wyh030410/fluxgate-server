#!/usr/bin/env bash
# Tests for ops/sold-proxy-copy.sh with a stub docker (no database). Run from anywhere:
#   bash deploy/sub2api/ops/test/sold-proxy-copy-test.sh
# P1 without --sheet-approved (none, misspelt, other case, second argument): exit 2, no query
# P2 with the flag: one read-only SELECT (PGOPTIONS read-only, no write statement), file 0600
#    with the row, nothing of it printed
# P3 two proxy rows in S-old: stops, no file left
# P4 an incomplete row: stops without echoing it, no file left
set -uo pipefail
ops=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
pass=0; failn=0
ok() { echo "ok   $*"; pass=$((pass + 1)); }
no() { echo "FAIL $*"; failn=$((failn + 1)); }
mkdir -p "$work/bin"
secret="pw-$(date +%s%N)"
row=$(jq -nc --arg p "$secret" '{protocol: "socks5", host: "proxy.invalid", port: 54321, username: "u-test", password: $p}')
cat > "$work/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_DIR/docker.log"
case "$STUB_ROWS" in
  one) printf '%s\n' "$STUB_ROW" ;;
  two) printf '%s\n%s\n' "$STUB_ROW" "$STUB_ROW" ;;
  bad) printf '%s\n' '{"protocol":"socks5","host":"","port":"x-secret-port"}' ;;
esac
STUB
chmod +x "$work/bin/docker"
run() { # rows args... -> rc
  local rows=$1; shift
  : > "$work/docker.log"; rm -f "$work/proxy.json"*
  PATH="$work/bin:$PATH" STUB_DIR="$work" STUB_ROWS="$rows" STUB_ROW="$row" PROXY_FILE="$work/proxy.json" \
    bash "$ops/sold-proxy-copy.sh" "$@" > "$work/out.log" 2>&1
}

allrefused=1
for args in "" "--sheet-approve" "--SHEET-APPROVED" "x --sheet-approved"; do
  # shellcheck disable=SC2086  # split the test arguments on purpose
  run one $args; rc=$?
  { [ "$rc" = 2 ] && [ ! -s "$work/docker.log" ] && [ ! -e "$work/proxy.json" ]; } || { allrefused=0; echo "  refused case '$args': rc=$rc"; }
done
[ "$allrefused" = 1 ] && ok "P1 no flag, misspelt, other case, second argument: exit 2, no query, no file" || no "P1"

run one --sheet-approved; rc=$?
q=$(cat "$work/docker.log")
if [ "$rc" = 0 ] && [ "$(stat -c %a "$work/proxy.json" 2>/dev/null)" = 600 ] && jq -e --arg p "$secret" '.password == $p' "$work/proxy.json" > /dev/null; then
  ok "P2 file written 0600 with the row"; else no "P2 rc=$rc $(tail -1 "$work/out.log")"; fi
[ "$(grep -c "^exec " "$work/docker.log")" = 1 ] && printf '%s' "$q" | grep -q 'PGOPTIONS=-c default_transaction_read_only=on' \
  && ok "P2 one query, read-only transaction" || no "P2 query: $(head -c 200 "$work/docker.log")"
printf '%s' "$q" | grep -Eiq '\b(insert|update|delete|drop|alter|create|truncate|grant|copy)\b' && no "P2 the query contains a write statement" || ok "P2 the query has no write statement"
grep -qE "$secret|proxy.invalid|u-test|54321" "$work/out.log" && no "P2 the copied values were printed" || ok "P2 nothing of the row is printed"

run two --sheet-approved; rc=$?
[ "$rc" = 1 ] && [ -z "$(ls "$work"/proxy.json* 2>/dev/null)" ] && ok "P3 two rows: stops, no file left" || no "P3 rc=$rc $(ls "$work")"

run bad --sheet-approved; rc=$?
[ "$rc" = 1 ] && [ -z "$(ls "$work"/proxy.json* 2>/dev/null)" ] && ! grep -q 'x-secret-port' "$work/out.log" \
  && ok "P4 incomplete row: stops without echoing it, no file left" || no "P4 rc=$rc $(tail -1 "$work/out.log")"

echo "passed $pass, failed $failn"
[ "$failn" = 0 ]
