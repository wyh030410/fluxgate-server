#!/bin/sh
# Desktop download assertions (desktop PR #37), read-only. Run on switch day after the new
# installer, SHA256SUMS.txt and latest.json are published, and by deploy-check on a fixture.
#   sh download-check.sh <base-url> [curl args...]
# - /download/latest.json: either 404 (not published; no installed client reads it, desktop
#   switch-day-client.md) or 200 with Content-Type application/json that parses as JSON;
#   never the site HTML;
# - /download/SHA256SUMS.txt: 200; every file it lists: 200 and the same sha256;
#   each installer is also checked as the desktop client downloads it (switch-day-client.md
#   section 5): no redirect, Content-Length equal to the bytes received, not text/html, and a
#   Range request answers 206;
# - /downloads/fluxgate-agent/tools/tool-versions.json (all client versions read it to install
#   Git and ffmpeg): 404 or {"schema":1,"tools":{...}} as application/json; with
#   REQUIRE_TOOLS=1 it must exist. Every tool url: 200 without redirect and Content-Length
#   equal to its "size" (TOOLS_SHA=1 also downloads each and compares "sha256");
# - a missing file under /download/ and /downloads/fluxgate-agent/: 404, not the site page.
# Exit 1 on any failure. Prints one line per check.
set -u
base=${1:?base url}; shift
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail=0
ok() { echo "ok   $*"; }
no() { echo "FAIL $*"; fail=1; }
get() { curl -sS -o "$tmp/body" -D "$tmp/hdr" --max-time 120 "$@" >/dev/null 2>&1; tr -d '\r' < "$tmp/hdr" > "$tmp/h"; awk 'NR==1{print $2}' "$tmp/h"; }
hv() { sed -n "s/^$1: *//Ip" "$tmp/h" | head -1; }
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
    len=$(hv content-length); size=$(wc -c < "$tmp/body" | tr -d ' '); ct=$(hv content-type)
    if [ "$len" = "$size" ] && ! printf '%s' "$ct" | grep -qi 'text/html'; then ok "$name Content-Length $len = bytes received, type $ct"
    else no "$name Content-Length='$len' received=$size type='$ct' (must match, never text/html)"; fi
    code=$(get "$@" -r 0-0 "$base/download/$name")
    if [ "$code" = 206 ] && hv content-range | grep -q "^bytes 0-0/$size$"; then ok "$name Range 206"; else no "$name Range: code=$code content-range='$(hv content-range)'"; fi
  done < "$tmp/sums"
else
  no "SHA256SUMS.txt code=$code"
fi
code=$(get "$@" "$base/downloads/fluxgate-agent/tools/tool-versions.json")
ctype=$(hv content-type)
if [ "$code" = 404 ] && [ "${REQUIRE_TOOLS:-0}" != 1 ]; then
  ok "tool-versions.json 404 (not published; in-app Git and ffmpeg downloads need it)"
elif [ "$code" = 200 ] && printf '%s' "$ctype" | grep -qi '^application/json' && command -v jq >/dev/null 2>&1 \
     && jq -e '.schema == 1 and (.tools | type == "object")' "$tmp/body" >/dev/null 2>&1; then
  cp "$tmp/body" "$tmp/tools"; ok "tool-versions.json 200 schema 1, tools: $(jq -r '.tools | keys | join(" ")' "$tmp/tools")"
  for id in $(jq -r '.tools | keys[]' "$tmp/tools"); do
    url=$(jq -r --arg i "$id" '.tools[$i].url // ""' "$tmp/tools"); size=$(jq -r --arg i "$id" '.tools[$i].size // ""' "$tmp/tools")
    sha=$(jq -r --arg i "$id" '.tools[$i].sha256 // ""' "$tmp/tools")
    case "$url" in https://*) ;; *) no "$id: url must be https ('$url')"; continue ;; esac
    code=$(curl -sS -I -o /dev/null -D "$tmp/hdr" --max-time 60 "$@" "$url" >/dev/null 2>&1; tr -d '\r' < "$tmp/hdr" > "$tmp/h"; awk 'NR==1{print $2}' "$tmp/h")
    len=$(hv content-length)
    if [ "$code" = 200 ] && [ "$len" = "$size" ]; then ok "$id: $url 200, no redirect, size $size"; else no "$id: $url code=$code Content-Length='$len' size=$size"; fi
    if [ "${TOOLS_SHA:-0}" = 1 ]; then
      code=$(get "$@" "$url"); got=$(sha256sum "$tmp/body" | cut -d' ' -f1)
      [ "$code" = 200 ] && [ "$got" = "$sha" ] && ok "$id: sha256 matches" || no "$id: sha256=$got want=$sha"
    fi
  done
else
  no "tool-versions.json code=$code type=$ctype (must be application/json with schema 1; never the site page)"
fi
for p in /download/fg-missing-$$.json /downloads/fluxgate-agent/fg-missing-$$.exe; do
  code=$(get "$@" "$base$p")
  if [ "$code" = 404 ]; then ok "$p 404"; else no "$p code=$code (a missing file must be 404, never the site page)"; fi
done
exit $fail
