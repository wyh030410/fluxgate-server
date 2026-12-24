#!/usr/bin/env bash
# Publish or withdraw the Windows client under https://fluxgate.tech/client/ (docs/SITE-DEPLOY.md, 客户端下载).
# Run on the host as root. It writes only into the web directory: no nginx reload, no service restart.
#   publish-client.sh publish <Fluxgate-Setup-x.y.z-x64.exe> <sha256> [YYYY-MM-DD]
#   publish-client.sh withdraw
#   publish-client.sh status
# publish: the SHA-256 is the one written down when the installer was built, never one computed on this
#   host. The installer goes in first, then SHA256SUMS.txt, and latest.json last, each by a rename, so
#   the site never offers a file that is not there yet. An installer that is already in place is not
#   overwritten with different content. Publishing an older version again is how to roll back.
# withdraw: removes latest.json, and the site stops offering the client. The installers stay.
set -euo pipefail
export LC_ALL=C
umask 022
dir=${CLIENT_DIR:-/var/www/fluxgate/client}
die() { echo "publish-client: $*" >&2; exit 1; }
sums() { ( cd "$dir" && for f in Fluxgate-Setup-*-x64.exe; do [ ! -f "$f" ] || sha256sum "$f"; done ) > "$1"; }

case "${1:-}" in
publish)
  [ $# = 3 ] || [ $# = 4 ] || die "usage: publish <installer> <sha256> [YYYY-MM-DD]"
  src=$2; want=$3; date=${4:-$(date -u +%F)}
  [ -f "$src" ] && [ ! -L "$src" ] || die "$src is not a file"
  file=$(basename -- "$src")
  [[ $file =~ ^Fluxgate-Setup-([0-9]{1,4}(\.[0-9]{1,4}){2})-x64\.exe$ ]] || die "$file: the name must be Fluxgate-Setup-<x.y.z>-x64.exe (a test build is not published)"
  version=${BASH_REMATCH[1]}
  [[ $want =~ ^[0-9a-f]{64}$ ]] || die "the SHA-256 must be 64 lowercase hex digits"
  [[ $date =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && [ "$(date -u -d "$date" +%F 2>/dev/null)" = "$date" ] || die "$date is not a date (YYYY-MM-DD)"
  [ "$(head -c 2 -- "$src")" = MZ ] || die "$file is not a Windows program"
  mkdir -p "$dir"
  tmp=$(mktemp -d "$dir/.publish.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
  # Copy first and check the copy, so that what was checked is what is served.
  cp -- "$src" "$tmp/$file"
  got=$(sha256sum "$tmp/$file" | cut -d' ' -f1)
  [ "$got" = "$want" ] || die "$file has SHA-256 $got, not $want"
  size=$(stat -c %s "$tmp/$file")
  [ "$size" -le 4294967296 ] || die "$file is larger than 4 GiB"
  if [ -e "$dir/$file" ]; then
    [ "$(sha256sum "$dir/$file" | cut -d' ' -f1)" = "$want" ] || die "$file is already published with other content: build a new version instead"
  else
    chmod 0644 "$tmp/$file"; mv "$tmp/$file" "$dir/$file"
  fi
  sums "$tmp/sums"; chmod 0644 "$tmp/sums"; mv "$tmp/sums" "$dir/SHA256SUMS.txt"
  printf '{ "version": "%s", "file": "%s", "sha256": "%s", "size": %s, "date": "%s" }\n' "$version" "$file" "$want" "$size" "$date" > "$tmp/latest.json"
  chmod 0644 "$tmp/latest.json"; mv "$tmp/latest.json" "$dir/latest.json"
  echo "published $file ($size bytes)"
  echo "now run: CLIENT=published sh tools/deploy-check/download-check.sh https://fluxgate.tech"
  ;;
withdraw)
  [ $# = 1 ] || die "usage: withdraw"
  rm -f "$dir/latest.json"
  echo "withdrawn: the site no longer offers a client; the installers in $dir stay"
  ;;
status)
  if [ -f "$dir/latest.json" ]; then cat "$dir/latest.json"; else echo "nothing published"; fi
  ;;
*) die "usage: publish-client.sh publish <installer> <sha256> [YYYY-MM-DD] | withdraw | status" ;;
esac
