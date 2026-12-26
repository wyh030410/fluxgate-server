#!/bin/sh
# Client downloads after the switch: the old addresses are closed (QA 9.5, security 2026-12-23 items
# 2 and 3), and /client/ serves the published Windows client or nothing (owner 2026-12-24). Read-only GETs.
#   [CLIENT=none|published] [CLIENT_FULL=1] sh download-check.sh <base-url> [curl args...]
# CLIENT says what must be the case; without it either state passes. CLIENT_FULL=1 also downloads the
# installer (about 250 MB) and compares its SHA-256.
# 1. Every path below answers 404 and is not a page of the site or the console (no installer,
#    old versions included, no SHA256SUMS.txt, no latest.json, no tool manifest):
#    /download/, /download, /downloads/, the installer names the site has ever linked, a random
#    name, SHA256SUMS.txt, latest.json, /downloads/fluxgate-agent/latest.json and
#    tools/tool-versions.json, plus every path in UPDATE_PATHS (space separated: the paths the
#    installed old client checks for updates, from desktop).
#    No answer carries Content-Disposition, and none is application/octet-stream.
# 2. The public site has no fixed client download link (the entry is built from /client/latest.json
#    in the browser, docs/SITE-DEPLOY.md): the pages /, /home.html, /models.html,
#    /docs.html and /playground.html, and every /site/*.js and /site/*.css they load, contain no
#    same-origin link or reference to /download or /downloads/, no #download anchor link and no
#    .exe file (external pages such as a tool vendor's /downloads page are not counted).
# 3. /client/: either latest.json is a plain 404, or its fields follow the
#    rules of the site, the installer it names is served as a download of that size, and
#    SHA256SUMS.txt has its line. Any other name under /client/ is a 404 in both states.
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
for p in / /home.html /models.html /docs.html /playground.html /connect.html; do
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
for p in /client /client/ "/client/fg-missing-$$.exe" "/client/Fluxgate-Setup-0.7.0-qa-$$-x64.exe" \
         /client/Fluxgate-Setup-latest-x64.exe /client/Fluxgate-Setup-9999.9999.9999-x64.exe /client/.publish; do
  code=$(get "$@" "$base$p")
  [ "$code" = 404 ] && [ -z "$(hv content-disposition)" ] && ! grep -qiE 'id="(app|root)"|<script' "$tmp/body" \
    && ok "$p 404" || no "$p code=$code (must be a plain 404)"
done
code=$(get "$@" "$base/client/latest.json")
if [ "$code" = 404 ] && ! grep -qiE 'id="(app|root)"|<script' "$tmp/body"; then
  state='no client published'
  [ "${CLIENT:-none}" = none ] && ok "/client/latest.json 404: $state" || no "/client/latest.json 404, but a published client is expected"
elif [ "$code" = 200 ]; then
  [ "${CLIENT:-published}" = published ] && ok "/client/latest.json 200" || no "/client/latest.json 200, but no client may be published"
  hv content-type | grep -qi '^application/json' || no "/client/latest.json type='$(hv content-type)' (must be application/json)"
  cp "$tmp/body" "$tmp/latest"
  field() { sed -n "s/.*\"$1\": *\"\{0,1\}\([^\",} ]*\).*/\1/p" "$tmp/latest" | head -1; }
  v=$(field version); f=$(field file); h=$(field sha256); n=$(field size); d=$(field date)
  state="client $v published"
  if printf '%s' "$v" | grep -Eq '^[0-9]{1,4}(\.[0-9]{1,4}){2}$' && [ "$f" = "Fluxgate-Setup-$v-x64.exe" ] \
     && printf '%s' "$h" | grep -Eq '^[0-9a-f]{64}$' && printf '%s' "$n" | grep -Eq '^[1-9][0-9]*$' \
     && printf '%s' "$d" | grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'; then
    ok "latest.json: $f, $n bytes, $d"
    code=$(get "$@" "$base/client/SHA256SUMS.txt")
    [ "$code" = 200 ] && grep -qxF "$h  $f" "$tmp/body" && ok "SHA256SUMS.txt has the line of $f" || no "SHA256SUMS.txt code=$code has no line for $f with the published hash"
    if [ "${CLIENT_FULL:-}" = 1 ]; then
      code=$(curl -sS -o "$tmp/exe" -D "$tmp/h" -w '%{http_code}' --max-time 1800 "$@" "$base/client/$f")
      got=$(sha256sum "$tmp/exe" | cut -d' ' -f1); rm -f "$tmp/exe"
      [ "$got" = "$h" ] && ok "$f: the downloaded file has the published SHA-256" || no "$f: the downloaded file has SHA-256 $got"
    else
      code=$(curl -sS -I -o "$tmp/h" -w '%{http_code}' --max-time 60 "$@" "$base/client/$f")
    fi
    tr -d '\r' < "$tmp/h" > "$tmp/h2"; mv "$tmp/h2" "$tmp/h"
    [ "$code" = 200 ] && [ "$(hv content-length)" = "$n" ] && [ "$(hv content-disposition)" = attachment ] \
      && ok "$f 200, a download of $n bytes" || no "$f code=$code length='$(hv content-length)' disposition='$(hv content-disposition)' (want 200, $n, attachment)"
  else
    no "latest.json breaks the rules of docs/SITE-DEPLOY.md: version='$v' file='$f' sha256='$h' size='$n' date='$d'"
  fi
else
  state=''; no "/client/latest.json code=$code (must be 200 or a plain 404)"
fi
[ "$fail" = 0 ] && echo "download-check OK: old downloads closed, $state" || echo "download-check FAILED" >&2
exit $fail
