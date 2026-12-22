#!/bin/sh
# Desktop download assertions (desktop PR #37), read-only. Run on switch day after the new
# installer, SHA256SUMS.txt and latest.json are published, and by deploy-check on a fixture.
#   sh download-check.sh <base-url> [curl args...]
# - /download/latest.json: either 404 (not published; no installed client reads it, desktop
#   switch-day-client.md) or 200 with Content-Type application/json that parses as JSON;
#   never the site HTML;
# - /download/SHA256SUMS.txt: 200; every file it lists: 200 and the same sha256;
# - a missing file under /download/ and /downloads/fluxgate-agent/: 404, not the site page.
# Exit 1 on any failure. Prints one line per check.
set -u
base=${1:?base url}; shift
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail=0
ok() { echo "ok   $*"; }
no() { echo "FAIL $*"; fail=1; }
get() { curl -sS -o "$tmp/body" -D "$tmp/hdr" --max-time 120 "$@" >/dev/null 2>&1; tr -d '\r' < "$tmp/hdr" > "$tmp/h"; awk 'NR==1{print $2}' "$tmp/h"; }
isjson() { if command -v jq >/dev/null 2>&1; then jq -e . "$1" >/dev/null 2>&1; else python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$1" 2>/dev/null; fi; }
code=$(get "$@" "$base/download/latest.json")
ctype=$(sed -n 's/^[Cc]ontent-[Tt]ype: *//p' "$tmp/h" | head -1)
if [ "$code" = 404 ]; then
  ok "latest.json 404 (not published)"
elif [ "$code" = 200 ] && printf '%s' "$ctype" | grep -qi '^application/json' && isjson "$tmp/body" && ! grep -qi '<html' "$tmp/body"; then
  ok "latest.json 200 $ctype, valid JSON"
else
  no "latest.json code=$code type=$ctype (must be 404, or 200 with application/json JSON; never the site page)"
fi
code=$(get "$@" "$base/download/SHA256SUMS.txt")
if [ "$code" = 200 ] && [ -s "$tmp/body" ]; then
  cp "$tmp/body" "$tmp/sums"; ok "SHA256SUMS.txt 200 ($(grep -c . "$tmp/sums") lines)"
  while read -r want name; do
    name=${name#\*}
    case "$name" in ''|*/*|*..*) no "SHA256SUMS.txt: bad name '$name'"; continue ;; esac
    code=$(get "$@" "$base/download/$name")
    got=$(sha256sum "$tmp/body" | cut -d' ' -f1)
    if [ "$code" = 200 ] && [ "$got" = "$want" ]; then ok "$name 200, sha256 matches"; else no "$name code=$code sha256=$got want=$want"; fi
  done < "$tmp/sums"
else
  no "SHA256SUMS.txt code=$code"
fi
for p in /download/fg-missing-$$.json /downloads/fluxgate-agent/fg-missing-$$.exe; do
  code=$(get "$@" "$base$p")
  if [ "$code" = 404 ]; then ok "$p 404"; else no "$p code=$code (a missing file must be 404, never the site page)"; fi
done
exit $fail
