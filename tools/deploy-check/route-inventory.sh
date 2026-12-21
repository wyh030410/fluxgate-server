#!/bin/sh
# N1: every first path segment that sub2api's server package writes as a string
# literal ("/x..."), in any non-test .go file and under any receiver (r.GET,
# r.Handle, engine.Any, a new file, a prefix list), must be in the reviewed
# inventory. A new segment fails: review it, close it in nginx or allow-list it
# (ROUTES.md §5), then add it to sub2api-route-segments.txt.
#   route-inventory.sh SERVER_DIR INVENTORY_FILE      exit 0 ok, 1 new segment, 2 usage
[ $# = 2 ] && [ -d "$1" ] && [ -f "$2" ] || { echo "usage: $0 SERVER_DIR INVENTORY_FILE" >&2; exit 2; }
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
export LC_ALL=C
find "$1" -name '*.go' ! -name '*_test.go' -print | xargs grep -hoE '"/[A-Za-z0-9_.:*@{}-]*' \
  | sed 's#^"/##; s#/.*##; s#^$#(root)#' | sort -u > "$w/cur"
[ "$(wc -l < "$w/cur")" -gt 100 ] || { echo "route inventory: could not read route literals from $1" >&2; exit 1; }
grep -v '^#' "$2" | sed '/^$/d' | sort -u > "$w/inv"
comm -23 "$w/cur" "$w/inv" > "$w/new"
if [ -s "$w/new" ]; then echo "route inventory: new path segment(s) in $1 not reviewed: $(tr '\n' ' ' < "$w/new")" >&2; exit 1; fi
exit 0
