# shellcheck shell=bash
# Shared helpers for ops/*.sh. Source only.
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
stack=${STACK_DIR:-$(dirname "$here")}
DC=(docker compose --project-directory "$stack" -f "$stack/compose.yml")
envval() { sed -nE "s/^$1=(.*)$/\1/p" "$stack/.env" | tail -1; }
log() { echo "$(date -u +%FT%TZ) $*"; }
die() { log "FAILED: $*" >&2; bash "$here/alert.sh" "$(basename "$0" .sh)" FAILED "$*" >/dev/null 2>&1 || true; exit 1; }
# A pinned reference: weishaw/sub2api:<tag>@sha256:<64 hex> (the official upstream image;
# there are no local builds, PLAN.md §2).
pinned_ref() { [[ "$1" =~ ^weishaw/sub2api:[0-9][0-9A-Za-z.-]*@sha256:[0-9a-f]{64}$ ]]; }
set_image() { # rewrite SUB2API_IMAGE in .env atomically, keeping mode 0600
  local tmp="$stack/.env.tmp.$$"
  ( umask 077; sed -E "s|^SUB2API_IMAGE=.*$|SUB2API_IMAGE=$1|" "$stack/.env" > "$tmp" )
  grep -qx "SUB2API_IMAGE=$1" "$tmp" || { rm -f "$tmp"; die "could not set SUB2API_IMAGE"; }
  chmod 0600 "$tmp"; mv "$tmp" "$stack/.env"
}
wait_healthy() { # container, seconds
  local s
  for _ in $(seq 1 "$2"); do
    s=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$1" 2>/dev/null || echo missing)
    [ "$s" = healthy ] && return 0
    sleep 1
  done
  log "$1 is $s after $2 s"; return 1
}
psql_su() { "${DC[@]}" exec -T postgres psql -U postgres -d postgres -At -v ON_ERROR_STOP=1 "$@"; }
HISTORY="$stack/upgrade-history.log"
