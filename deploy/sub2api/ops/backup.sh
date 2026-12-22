#!/usr/bin/env bash
# Encrypted backup of the sub2api stack. Run as root (cron: ops/cron.example).
#   bash ops/backup.sh [label]        label: daily (default) | pre-upgrade | manual
# Writes, in $BACKUP_DIR (root 0700, outside every container volume):
#   sub2api-<UTC>-<label>.db.dump.gpg    pg_dump -Fc of database sub2api
#   sub2api-<UTC>-<label>.appdata.tgz.gpg  the app-data volume (config.yaml, pricing file)
#   sub2api-<UTC>-<label>.env.gpg       the stack .env (secrets, including TOTP_ENCRYPTION_KEY and
#                                        JWT_SECRET): without it a restore cannot decrypt 2FA secrets
#   sub2api-<UTC>-<label>.counts        row count per table (no content), for restore-drill.sh
#   MANIFEST                               one line per file: time, size, sha256, key id (none for .counts)
# The database is read with the role sub2api_backup (member of pg_read_all_data only; initdb),
# never the superuser (credential control 2).
# Plaintext never touches the disk: pg_dump and tar stream through gpg, encrypted to
# the public key BACKUP_GPG_FPR only. This host has no private key (checked each run).
# Retention: files of this script older than BACKUP_KEEP_DAYS are removed, but the
# newest 3 database backups are always kept. Nothing else in the directory is touched.
# Any failure posts an alert (ops/alert.sh) and exits non-zero.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); stack=${STACK_DIR:-$(dirname "$here")}
label=${1:-daily}
case "$label" in daily|pre-upgrade|manual) ;; *) echo "label: daily|pre-upgrade|manual" >&2; exit 2 ;; esac
envval() { sed -nE "s/^$1=(.*)$/\1/p" "$stack/.env" | tail -1; }
fpr=$(envval BACKUP_GPG_FPR); dir=$(envval BACKUP_DIR); keep=$(envval BACKUP_KEEP_DAYS); pub=$(envval BACKUP_GPG_PUBKEY)
# BACKUP_PULL_GROUP: the group of the SSH account the workstation pulls with (ops/pull-backups.sh).
# Encrypted files and the manifest become group-readable (0640); nothing else changes.
pullgrp=$(envval BACKUP_PULL_GROUP)
dir=${dir:-/var/backups/fluxgate-sub2api}; keep=${keep:-14}; pub=${pub:-$here/backup-pubkey.asc}
DC="docker compose --project-directory $stack -f $stack/compose.yml"
fail() { echo "backup FAILED: $*" >&2; bash "$here/alert.sh" backup FAILED "$label: $*" || true; exit 1; }
[ -n "$fpr" ] || fail "BACKUP_GPG_FPR is empty"
# one ops command at a time (an upgrade stops the app); upgrade.sh already holds the lock
if [ "${FLOCK_HELD:-}" != 1 ]; then
  exec 9>"$stack/.ops.lock"; got=
  for _ in $(seq 1 900); do flock -n 9 && { got=1; break; }; sleep 1; done   # portable: no flock -w
  [ -n "$got" ] || fail "ops lock busy for 15 min"
fi
umask 077
mkdir -p "$dir"; chmod 0700 "$dir"
if [ -n "$pullgrp" ]; then chgrp "$pullgrp" "$dir" && chmod 0750 "$dir" || fail "cannot give group $pullgrp read access to $dir"; fi
# a throwaway keyring with only the public key; no private key can exist in it
gh=$(mktemp -d); trap 'rm -rf "$gh"' EXIT
gpg --homedir "$gh" --batch -q --import "$pub" 2>/dev/null || fail "cannot import $pub"
gpg --homedir "$gh" --batch --with-colons --list-keys "$fpr" 2>/dev/null | grep -q "^fpr:::::::::$fpr:" || fail "BACKUP_GPG_FPR does not match $pub"
[ -z "$(gpg --homedir "$gh" --batch --list-secret-keys 2>/dev/null)" ] || fail "a private key is present"
# no private key in the default GnuPG homes (security S4): root's and every account's ~/.gnupg.
# File checks only (GnuPG 2.1+ keeps secret keys in private-keys-v1.d, 1.x in secring.gpg),
# so no other keyring is opened or modified. This automated check covers ONLY these default
# locations: a key kept under another GNUPGHOME is not seen here. The whole-disk search is a
# manual pre-switch item (RUNBOOK section 7, item 8).
for home in $( { echo /root; getent passwd | cut -d: -f6; ls -d /home/* 2>/dev/null; } | sort -u); do
  g=$home/.gnupg; [ -d "$g" ] || continue
  if [ -n "$(ls -A "$g/private-keys-v1.d" 2>/dev/null)" ] || [ -s "$g/secring.gpg" ]; then
    fail "a private key is present in $g (backups must only be decryptable on the owner's workstation)"
  fi
done
enc() { gpg --homedir "$gh" --batch --yes --trust-model always --compress-algo none -e -r "$fpr" -o "$1"; }
ts=$(date -u +%Y%m%dT%H%M%SZ); base="$dir/sub2api-$ts-$label"
# 1. database (custom format, consistent snapshot, low priority)
$DC exec -T postgres sh -c 'exec ionice -c3 nice -n19 pg_dump -U sub2api_backup -d sub2api -Fc --serializable-deferrable' \
  | enc "$base.db.dump.gpg.partial" || fail "pg_dump or gpg failed"
# shellcheck disable=SC2015
[ -s "$base.db.dump.gpg.partial" ] && mv "$base.db.dump.gpg.partial" "$base.db.dump.gpg" || fail "empty database backup"
# row counts of the same moment (taken right after the dump; counts only), for the restore drill
$DC exec -T postgres psql -U sub2api_backup -d sub2api -At -v ON_ERROR_STOP=1 < "$here/table-counts.sql" > "$base.counts" || fail "row counts failed"
# 2. app data volume (no logs)
$DC exec -T sub2api sh -c 'cd /app/data && tar -czf - --exclude=./logs .' \
  | enc "$base.appdata.tgz.gpg.partial" || fail "app data tar or gpg failed"
mv "$base.appdata.tgz.gpg.partial" "$base.appdata.tgz.gpg"
# 2b. the stack .env, encrypted like the rest (restore needs TOTP_ENCRYPTION_KEY and the other secrets)
enc "$base.env.gpg.partial" < "$stack/.env" || fail ".env gpg failed"
[ -s "$base.env.gpg.partial" ] && mv "$base.env.gpg.partial" "$base.env.gpg" || fail "empty .env backup"
# 3. manifest: the OpenPGP header shows the recipient key id; no private key is needed for that
for f in "$base.db.dump.gpg" "$base.appdata.tgz.gpg" "$base.env.gpg"; do
  # list-packets exits 2 here (no secret key to decrypt with, by design); only the header matters
  kid=$( { gpg --homedir "$gh" --batch --list-packets "$f" 2>/dev/null || true; } | sed -nE 's/.*pubkey enc packet: version [0-9]+, algo [0-9]+, keyid ([0-9A-F]+).*/\1/p' | head -1)
  [ -n "$kid" ] || fail "no public-key encryption header in $(basename "$f")"
  printf '%s %s size=%s sha256=%s keyid=%s\n' "$ts" "$(basename "$f")" "$(stat -c %s "$f")" "$(sha256sum "$f" | cut -d' ' -f1)" "$kid" >> "$dir/MANIFEST"
done
# the row counts are listed too, so the workstation pull can verify them (security S7)
printf '%s %s size=%s sha256=%s keyid=none\n' "$ts" "$(basename "$base.counts")" "$(stat -c %s "$base.counts")" "$(sha256sum "$base.counts" | cut -d' ' -f1)" >> "$dir/MANIFEST"
chmod 0600 "$base".* "$dir/MANIFEST"
if [ -n "$pullgrp" ]; then chgrp "$pullgrp" "$base".* "$dir/MANIFEST" && chmod 0640 "$base".* "$dir/MANIFEST" || fail "chgrp $pullgrp failed"; fi
# 4. retention: only this script's files, never the newest 3 database backups
newest=$(ls -1t "$dir"/sub2api-*.db.dump.gpg 2>/dev/null | head -3)
find "$dir" -maxdepth 1 -type f \( -name 'sub2api-*.db.dump.gpg' -o -name 'sub2api-*.appdata.tgz.gpg' -o -name 'sub2api-*.env.gpg' -o -name 'sub2api-*.counts' \) -mtime +"$keep" | while read -r f; do
  stem=${f%.db.dump.gpg}; stem=${stem%.appdata.tgz.gpg}; stem=${stem%.env.gpg}; stem=${stem%.counts}
  case "$newest" in *"$stem.db.dump.gpg"*) continue ;; esac
  rm -f -- "$f" && echo "pruned $(basename "$f")"
done
echo "backup ok: $(basename "$base").db.dump.gpg ($(stat -c %s "$base.db.dump.gpg") bytes), appdata ($(stat -c %s "$base.appdata.tgz.gpg") bytes)"
