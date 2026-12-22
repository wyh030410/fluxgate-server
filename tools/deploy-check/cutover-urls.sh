#!/bin/sh
# Assert every legacy and new entry point of fluxgate.tech and of the sub2api
# admin hostname after the cutover (security E1/E4, G7, M1, L6, L9). Read-only
# GETs plus POSTs without credentials or bodies that could write; run against
# the drill or production after "open".
#   sh cutover-urls.sh <base-url> <admin-base-url> [curl --resolve args...]
# Rows whose path starts with "admin:" go to <admin-base-url>. The admin hostname
# is closed to the internet (security S1, pool.hardened.conf "return 403;"), so by
# default (ADMIN_MODE=denied) every admin row must answer 403 and the row's own
# expectation is not used. ADMIN_MODE=allowlist checks the rows as written: run it
# only from an allow-listed address, or against a drill config with the allow-list.
# A needle that
# starts with "hdr:" must match a response header line (case-insensitive,
# e.g. "hdr:^content-security-policy:.*nonce-"); otherwise it must occur in
# the body. Exit 1 on any mismatch. Prints one line per URL.
set -u
base=${1:?base url}; admin=${2:?admin base url}; shift 2
admin_mode=${ADMIN_MODE:-denied}
case "$admin_mode" in denied|allowlist) ;; *) echo "ADMIN_MODE: denied|allowlist" >&2; exit 2 ;; esac
list=$(dirname "$0")/cutover-urls.tsv
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail=0; n=0
while IFS='	' read -r method path want mode needle why; do
  case "$method" in ''|\#*) continue ;; esac
  n=$((n+1))
  case "$path" in admin:*) url="$admin${path#admin:}"
    [ "$admin_mode" = denied ] && { want=403; mode=-; needle=-; why="admin hostname closed (S1)"; } ;;
    *) url="$base$path" ;; esac
  curl -sS -o "$tmp/body" -D "$tmp/hdr" -X "$method" --max-time 20 "$@" "$url" >/dev/null 2>&1
  tr -d '\r' < "$tmp/hdr" > "$tmp/h"
  got=$(awk 'NR==1{print $2}' "$tmp/h")
  gotmode=$(awk -F': ' 'tolower($1)=="x-fluxgate-mode"{print $2}' "$tmp/h")
  ok=1
  [ "$got" = "$want" ] || ok=0
  [ "$mode" = "-" ] || [ "$gotmode" = "$mode" ] || ok=0
  case "$needle" in
    -) ;;
    hdr:*) grep -Eqi -- "${needle#hdr:}" "$tmp/h" || ok=0 ;;
    *) grep -q -- "$needle" "$tmp/body" || ok=0 ;;
  esac
  if [ $ok = 1 ]; then echo "ok   $method $path $got ${gotmode:--}"; else echo "FAIL $method $path got=$got mode=${gotmode:--} want=$want/$mode/$needle ($why)"; fail=1; fi
  : > "$tmp/hdr"; : > "$tmp/body"
done < "$list"
echo "checked $n urls"
exit $fail
