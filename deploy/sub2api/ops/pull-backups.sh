#!/usr/bin/env bash
# Runs on the operator workstation (Windows, Git Bash), never on the server. Pulls the
# public-key-encrypted backups over SSH into a local folder and checks each file against the
# server MANIFEST (sha256). It only ever handles encrypted files: it never reads, needs or
# touches the private key. If the workstation was off, the next run catches up, because the
# server keeps BACKUP_KEEP_DAYS days of copies. Never deletes anything locally.
#   bash ops/pull-backups.sh [ssh-host] [local-dir]
# Defaults: ssh host "fluxgate", F:/fluxgate-backups/sub2api, server dir /var/backups/fluxgate-sub2api.
set -euo pipefail
host=${1:-fluxgate}; dst=${2:-/f/fluxgate-backups/sub2api}; src=${PULL_SRC:-/var/backups/fluxgate-sub2api}
mkdir -p "$dst"
log() { printf '%s pull-backups: %s\n' "$(date -u +%FT%TZ)" "$*" | tee -a "$dst/pull.log"; }
ssh_() { ssh -o BatchMode=yes -o ConnectTimeout=20 "$host" "$@"; }
manifest=$(ssh_ "cat '$src/MANIFEST'") || { log "FAILED: cannot read $src/MANIFEST on $host"; exit 1; }
remote=$(ssh_ "cd '$src' && ls -1 sub2api-*.db.dump.gpg sub2api-*.appdata.tgz.gpg sub2api-*.counts 2>/dev/null") || true
new=0; bad=0
for f in $remote; do
  [ -s "$dst/$f" ] && continue
  case "$f" in *.gpg) ;; *.counts) ;; *) continue ;; esac   # encrypted files and row counts only
  scp -q -o BatchMode=yes "$host:$src/$f" "$dst/$f.partial" || { log "FAILED: scp $f"; bad=$((bad+1)); continue; }
  if [ "${f##*.}" = gpg ]; then
    want=$(printf '%s\n' "$manifest" | awk -v n="$f" '$2==n {sub("sha256=","",$4); print $4}' | tail -1)
    got=$(sha256sum "$dst/$f.partial" | cut -d' ' -f1)
    [ -n "$want" ] && [ "$want" = "$got" ] || { log "FAILED: sha256 mismatch or not in MANIFEST: $f"; rm -f "$dst/$f.partial"; bad=$((bad+1)); continue; }
  fi
  mv "$dst/$f.partial" "$dst/$f"; new=$((new+1))
done
printf '%s\n' "$manifest" > "$dst/MANIFEST"
newest=$(ls -1t "$dst"/sub2api-*.db.dump.gpg 2>/dev/null | head -1)
log "new=$new failed=$bad newest=$(basename "${newest:-none}")"
[ "$bad" = 0 ]
