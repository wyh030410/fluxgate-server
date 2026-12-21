#!/usr/bin/env bash
# Consistent, encrypted backups of the new-api (PG15) and sub2api (PG17) databases.
#
# Usage (on the host, as ubuntu, from a staging directory that also holds
# newapi-counts.sql, sub2api-counts.sql and the recipient public key):  gitleaks:allow (file names, no secret)
#   bash backup-db.sh <label> <recipient-pubkey.asc> <recipient-fingerprint>
#
# - pg_dump -Fc --serializable-deferrable runs inside each DB container at
#   idle I/O priority (ionice -c3) and nice 19; gpg runs at nice 19 on the host.
# - Plaintext never touches the disk: pg_dump | tee (sha256 of plaintext) | gpg.
#   The private key is never on the server.
# - Output: /home/ubuntu/backups/pre-sub2api-<label>.XXXXXXXX (0700, files 0600),
#   outside /var/www and outside both compose directories.
# - Counts/totals are taken before and after each dump. Business rows equal
#   before and after mean the snapshot equals those counts.
set -Eeuo pipefail
label=${1:?label}; pub=${2:?pubkey}; fpr=${3:?fingerprint}
here=$(cd "$(dirname "$0")" && pwd)
umask 077
exec 8>/home/ubuntu/staging/fluxgate-new-api-release.lock
flock -n 8
dir=$(mktemp -d "/home/ubuntu/backups/pre-sub2api-$label.XXXXXXXX")
chmod 700 "$dir"
export GNUPGHOME="$dir/.gnupg"
mkdir -m 700 "$GNUPGHOME"
gpg --batch --quiet --import "$pub"
test "$(gpg --batch --with-colons --list-keys "$fpr" | awk -F: '/^fpr/{print $10; exit}')" = "$fpr"

need_kb=$((10 * 1024 * 1024)) # refuse to run with less than 10 GiB free
free_kb=$(df --output=avail -k /home/ubuntu/backups | tail -1)
test "$free_kb" -gt "$need_kb"

dump() { # name container user db countsql
  local name=$1 ctr=$2 user=$3 db=$4 sql=$5 ts
  ts=$(date -u +%Y%m%dT%H%M%SZ)
  sudo -n docker exec -i "$ctr" psql -U "$user" -d "$db" -At -F '|' < "$here/$sql" > "$dir/$name-counts-before.txt"
  sudo -n docker exec "$ctr" sh -c "exec ionice -c3 nice -n 19 pg_dump -U '$user' -d '$db' -Fc --serializable-deferrable" \
    | tee >(sha256sum | cut -d' ' -f1 > "$dir/$name-$ts.dump.plain.sha256") \
    | nice -n 19 gpg --batch --quiet --trust-model always --recipient "$fpr" --encrypt --output "$dir/$name-$ts.dump.gpg"
  sudo -n docker exec -i "$ctr" psql -U "$user" -d "$db" -At -F '|' < "$here/$sql" > "$dir/$name-counts-after.txt"
  for i in 1 2 3 4 5; do test -s "$dir/$name-$ts.dump.plain.sha256" && break; sleep 1; done
  sha256sum "$dir/$name-$ts.dump.gpg" | cut -d' ' -f1 > "$dir/$name-$ts.dump.gpg.sha256"
  # ops_* metric tables change every minute in sub2api; compare business lines only
  if diff <(grep -v '^table|ops_' "$dir/$name-counts-before.txt") <(grep -v '^table|ops_' "$dir/$name-counts-after.txt") > "$dir/$name-counts.diff"; then
    echo "$name consistent=yes created=$ts"
  else
    echo "$name consistent=CHANGED-DURING-DUMP created=$ts (see $name-counts.diff)"
  fi
}
{
  echo "label=$label host=$(hostname) started=$(date -u +%FT%TZ) recipient=$fpr"
  echo "newapi_image=$(sudo -n docker inspect new-api --format '{{.Config.Image}} {{.Image}}')"
  echo "sub2api_image=$(sudo -n docker inspect sub2api --format '{{.Config.Image}}')"
  dump newapi postgres root new-api newapi-counts.sql
  dump sub2api sub2api-postgres sub2api sub2api sub2api-counts.sql
  echo "finished=$(date -u +%FT%TZ)"
} | tee "$dir/MANIFEST.txt"
rm -rf "$GNUPGHOME"
chmod 600 "$dir"/*
stat -c '%a %U %s %n' "$dir" "$dir"/* | tee -a "$dir/MANIFEST.txt"
echo "BACKUP_DIR=$dir"
