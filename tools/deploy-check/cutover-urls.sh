#!/bin/sh
# Assert every legacy and new entry point of fluxgate.tech after the cutover
# (security E1/E4). Read-only GETs plus POSTs without credentials or bodies
# that could write; run against the drill or production after "open".
#   sh cutover-urls.sh <base-url> [curl --resolve args...]
# Exit 1 on any mismatch. Prints one line per URL.
set -u
base=${1:?base url}; shift
list=$(dirname "$0")/cutover-urls.tsv
fail=0
while IFS='	' read -r method path want mode needle why; do
  case "$method" in ''|\#*) continue ;; esac
  out=$(curl -sS -o /tmp/cutover-urls.body -D - -X "$method" --max-time 20 "$@" "$base$path" 2>/dev/null | tr -d '\r')
  got=$(printf '%s\n' "$out" | awk 'NR==1{print $2}')
  gotmode=$(printf '%s\n' "$out" | awk -F': ' 'tolower($1)=="x-fluxgate-mode"{print $2}')
  ok=1
  [ "$got" = "$want" ] || ok=0
  [ "$mode" = "-" ] || [ "$gotmode" = "$mode" ] || ok=0
  [ "$needle" = "-" ] || grep -q -- "$needle" /tmp/cutover-urls.body || ok=0
  if [ $ok = 1 ]; then echo "ok   $method $path $got ${gotmode:--}"; else echo "FAIL $method $path got=$got mode=${gotmode:--} want=$want/$mode/$needle ($why)"; fail=1; fi
done < "$list"
rm -f /tmp/cutover-urls.body
exit $fail
