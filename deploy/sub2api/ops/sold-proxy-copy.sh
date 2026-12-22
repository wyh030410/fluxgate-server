#!/usr/bin/env bash
# GATED (RUNBOOK section 1, step 1): copies S-old's upstream proxy into a root-only file for
# ops/admin-config.sh, which then creates the entry s-old-socks5 (PLAN section 8, coco 2026-12-22).
# Run it ONLY after coco has confirmed that the owner approved the go-live sheet with the line
# "worker 从 S-old 库复制代理凭据". Until then nothing reads that credential, not even read-only.
#   sudo bash ops/sold-proxy-copy.sh --sheet-approved
# It runs one read-only SELECT (default_transaction_read_only=on) in S-old's postgres container (container sub2api-postgres) and writes
# protocol, host, port, username and password as JSON to PROXY_FILE (default
# /root/fluxgate-proxy.json, mode 0600). It prints none of them. Delete the file after
# admin-config.sh apply: sudo rm -f /root/fluxgate-proxy.json
set +x
set -euo pipefail
[ "${1:-}" = --sheet-approved ] || { echo "refusing: run only after coco confirms the owner approved the go-live sheet line (RUNBOOK section 1, step 1)" >&2; exit 2; }
out=${PROXY_FILE:-/root/fluxgate-proxy.json}
ctr=${SOLD_PG_CONTAINER:-sub2api-postgres}
q="select json_build_object('protocol', protocol, 'host', host, 'port', port, 'username', username, 'password', password)
     from proxies where deleted_at is null and status = 'active' and protocol in ('socks5', 'socks5h')"
umask 077
tmp=$(mktemp "${out}.XXXXXX")
trap 'rm -f "$tmp"' EXIT
# shellcheck disable=SC2016  # $POSTGRES_USER and $POSTGRES_DB expand inside the container
docker exec -e PGOPTIONS='-c default_transaction_read_only=on' "$ctr" sh -c 'psql -U "$POSTGRES_USER" -d "${POSTGRES_DB:-sub2api}" -At -v ON_ERROR_STOP=1 -c "$1"' sh "$q" > "$tmp"
rows=$(grep -c . "$tmp" || true)
[ "$rows" = 1 ] || { echo "expected exactly one active socks5 proxy in S-old, found $rows; stopping" >&2; exit 1; }
jq -e '(.protocol | type) == "string" and (.host | length) > 0 and (.port | tonumber) > 0' "$tmp" > /dev/null 2>&1 || { echo "the S-old proxy row is incomplete; stopping" >&2; exit 1; }
chmod 0600 "$tmp"; mv "$tmp" "$out"; trap - EXIT
echo "written $out (mode $(stat -c %a "$out")); now run ops/admin-config.sh, then delete the file"
