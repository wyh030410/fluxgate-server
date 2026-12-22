#!/usr/bin/env bash
# Runs on the operator workstation (Windows, Git Bash), never on the server. Pulls the
# public-key-encrypted backups over SFTP into a local folder. It only ever handles encrypted
# files and row counts: it never reads, needs or touches the private key. If the workstation
# was off, the next run catches up, because the server keeps BACKUP_KEEP_DAYS days of copies.
# Never deletes anything locally.
#   bash ops/pull-backups.sh [ssh-host] [local-dir]
# Defaults: ssh host "fluxgate-backup-pull" (the dedicated pull account, RUNBOOK section 2),
# F:/fluxgate-backups/sub2api, server dir /var/backups/fluxgate-sub2api.
#
# The server is not trusted for file names (security S7):
# - only names listed in the server MANIFEST are fetched, and only if they match the fixed
#   backup name pattern (no "/", no "..", no other characters);
# - every fetched file, .counts included, must match its MANIFEST sha256 or it is discarded;
# - a failure to read the MANIFEST or the listing, or any rejected or bad file, exits non-zero.
set -euo pipefail
host=${1:-fluxgate-backup-pull}; dst=${2:-/f/fluxgate-backups/sub2api}; src=${PULL_SRC:-/var/backups/fluxgate-sub2api}
mkdir -p "$dst"
log() { printf '%s pull-backups: %s\n' "$(date -u +%FT%TZ)" "$*" | tee -a "$dst/pull.log"; }
# sftp only: the pull account can be limited to internal-sftp (no shell, no commands)
sftp_() { sftp -q -b - -o BatchMode=yes -o ConnectTimeout=20 "$host"; }
name_re='^sub2api-[0-9]{8}T[0-9]{6}Z-(daily|pre-upgrade|manual)\.(db\.dump\.gpg|appdata\.tgz\.gpg|env\.gpg|counts)$'
tmp=$(mktemp -d "$dst/.pull.XXXXXX"); trap 'rm -rf "$tmp"' EXIT   # on the target drive, not C:
printf 'get %s/MANIFEST %s/MANIFEST\n' "$src" "$tmp" | sftp_ >/dev/null 2>&1 && [ -s "$tmp/MANIFEST" ] \
  || { log "FAILED: cannot read $src/MANIFEST on $host"; exit 1; }
printf 'ls -1 %s\n' "$src" | sftp_ > "$tmp/listing" 2>/dev/null \
  || { log "FAILED: cannot list $src on $host"; exit 1; }
# server names, basename only (sftp prints the path it was given)
sed -e 's/\r$//' -e 's|.*/||' "$tmp/listing" | grep -v '^sftp>' > "$tmp/remote" || true
new=0; bad=0
# MANIFEST lines: <ts> <name> size=<n> sha256=<hex> keyid=<id|none>
while read -r _ f _ sha _; do
  [ -n "${f:-}" ] || continue
  if ! printf '%s\n' "$f" | grep -Eq "$name_re"; then
    log "FAILED: rejected MANIFEST name (pattern): $(printf '%s' "$f" | tr -c 'A-Za-z0-9._-' '?')"; bad=$((bad+1)); continue
  fi
  want=${sha#sha256=}
  printf '%s\n' "$want" | grep -Eq '^[0-9a-f]{64}$' || { log "FAILED: no sha256 in MANIFEST for $f"; bad=$((bad+1)); continue; }
  [ -s "$dst/$f" ] && continue
  grep -qxF "$f" "$tmp/remote" || continue      # pruned on the server; nothing to fetch
  printf 'get %s/%s %s/%s.partial\n' "$src" "$f" "$dst" "$f" | sftp_ >/dev/null 2>&1 \
    || { log "FAILED: sftp get $f"; rm -f "$dst/$f.partial"; bad=$((bad+1)); continue; }
  got=$(sha256sum "$dst/$f.partial" | cut -d' ' -f1)
  [ "$want" = "$got" ] || { log "FAILED: sha256 mismatch: $f"; rm -f "$dst/$f.partial"; bad=$((bad+1)); continue; }
  mv "$dst/$f.partial" "$dst/$f"; new=$((new+1))
done < <(sed 's/\r$//' "$tmp/MANIFEST")
# server files that the MANIFEST does not list are never fetched (for example a failed run)
unlisted=$(awk 'NR==FNR {m[$2]=1; next} !($0 in m)' <(sed 's/\r$//' "$tmp/MANIFEST") "$tmp/remote" | grep -Ec "$name_re" || true)
[ "${unlisted:-0}" = 0 ] || log "note: $unlisted server backup file(s) not in MANIFEST were ignored"
cp "$tmp/MANIFEST" "$dst/MANIFEST"
newest=$(ls -1t "$dst"/sub2api-*.db.dump.gpg 2>/dev/null | head -1 || true)
log "new=$new failed=$bad newest=$(basename "${newest:-none}")"
[ "$bad" = 0 ]
