#!/bin/sh
# No client downloads after the switch (owner 2026-12-23: the desktop client project is dropped;
# QA 9.5, security 2026-12-23 items 2 and 3). Read-only GETs.
#   sh download-check.sh <base-url> [curl args...]
# 1. Every path below answers 404 and is not a page of the site or the console (no installer,
#    old versions included, no SHA256SUMS.txt, no latest.json, no tool manifest):
#    /download/, /download, /downloads/, the installer names the site has ever linked, a random
#    name, SHA256SUMS.txt, latest.json, /downloads/fluxgate-agent/latest.json and
#    tools/tool-versions.json, plus every path in UPDATE_PATHS (space separated: the paths the
#    installed old client checks for updates, from desktop).
#    No answer carries Content-Disposition, and none is application/octet-stream.
# 2. The public site has no client download entry: the pages /, /home.html, /models.html,
#    /docs.html and /playground.html, and every /site/*.js and /site/*.css they load, contain no
#    same-origin link or reference to /download or /downloads/, no #download anchor link and no
#    .exe file (external pages such as a tool vendor's /downloads page are not counted).
# Exit 1 on any failure. Prints one line per check.
set -u
base=${1:?base url}; shift
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail=0
ok() { echo "ok   $*"; }
no() { echo "FAIL $*"; fail=1; }
get() { curl -sS -o "$tmp/body" -D "$tmp/hdr" --max-time 60 "$@" >/dev/null 2>&1; tr -d '\r' < "$tmp/hdr" > "$tmp/h"; awk 'NR==1{print $2}' "$tmp/h"; }
hv() { sed -n "s/^$1: *//Ip" "$tmp/h" | head -1; }

for p in /download/ /download /downloads/ /downloads \
         /download/Fluxgate-Setup-latest-x64.exe /download/Fluxgate-Setup-0.6.6-x64.exe \
         /download/Fluxgate-Setup-0.6.3-r3-x64.exe /download/Fluxgate-Setup-0.6.3-x64.exe \
         "/download/fg-missing-$$.exe" /download/SHA256SUMS.txt /download/latest.json \
         /downloads/fluxgate-agent/latest.json /downloads/fluxgate-agent/tools/tool-versions.json \
         /downloads/fluxgate-agent/Fluxgate-Setup-latest-x64.exe ${UPDATE_PATHS:-}; do
  code=$(get "$@" "$base$p")
  ct=$(hv content-type); cd=$(hv content-disposition)
  if [ "$code" = 404 ] && [ -z "$cd" ] && ! printf '%s' "$ct" | grep -qi 'octet-stream' \
     && ! grep -qiE 'id="(app|root)"|<script' "$tmp/body"; then
    ok "$p 404 (nginx's own, no file, not a site page)"
  else
    no "$p code=$code type='$ct' disposition='$cd' (must be a plain 404: no installer, no checksum file, no feed, never a site page)"
  fi
done

: > "$tmp/assets"
for p in / /home.html /models.html /docs.html /playground.html; do
  code=$(get "$@" "$base$p")
  if [ "$code" != 200 ]; then no "$p code=$code (site page expected)"; continue; fi
  cp "$tmp/body" "$tmp/page"
  grep -oE '/site/[A-Za-z0-9._/-]+\.(js|css)' "$tmp/page" >> "$tmp/assets"
  hits=$(grep -oiE '(href|src|action)="((https?://(www\.)?fluxgate\.tech)?/downloads?([/?#][^"]*)?|[^"]*#download[^"]*|[^"]*\.exe)"' "$tmp/page" | sort -u | head -5 | tr '\n' ' ')
  [ -z "$hits" ] && ok "$p: no client download link" || no "$p: download link(s): $hits"
done
for a in $(sort -u "$tmp/assets"); do
  code=$(get "$@" "$base$a")
  [ "$code" = 200 ] || { no "$a code=$code (loaded by a site page)"; continue; }
  hits=$(grep -oiE '["'"'"'`]((https?://(www\.)?fluxgate\.tech)?/downloads?/[^"'"'"'`]*|[^"'"'"'` ]*#download|[^"'"'"'` ]*\.exe)["'"'"'`]' "$tmp/body" | sort -u | head -5 | tr '\n' ' ')
  [ -z "$hits" ] && ok "$a: no client download reference" || no "$a: download reference(s): $hits"
done
[ "$fail" = 0 ] && echo "download-check OK: no client download" || echo "download-check FAILED" >&2
exit $fail
