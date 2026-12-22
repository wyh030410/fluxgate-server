#!/bin/sh
# Create .env from .env.example with fresh random secrets (32 bytes or more each).
#   sh ops/gen-env.sh <admin-email> [stack dir, default: the directory above ops/]
# Refuses to overwrite an existing .env. Prints only key names and lengths.
set -eu
email=${1:?admin email}
dir=${2:-$(cd "$(dirname "$0")/.." && pwd)}
env="$dir/.env"
[ -e "$env" ] && { echo "refusing: $env exists" >&2; exit 1; }
rand() { head -c "$1" /dev/urandom | od -An -tx1 | tr -d ' \n'; }
umask 077
tmp="$env.tmp.$$"
trap 'rm -f "$tmp"' EXIT
while IFS= read -r line; do
  case "$line" in
    PG_SUPERUSER_PASSWORD=|APP_DB_PASSWORD=|REDIS_PASSWORD=|JWT_SECRET=|ADMIN_PASSWORD=)
      printf '%s%s\n' "$line" "$(rand 32)" ;;
    TOTP_ENCRYPTION_KEY=)
      printf '%s%s\n' "$line" "$(rand 32)" ;;   # 64 hex characters = 32 bytes, as sub2api expects
    ADMIN_EMAIL=)
      printf '%s%s\n' "$line" "$email" ;;
    *) printf '%s\n' "$line" ;;
  esac
done < "$dir/.env.example" > "$tmp"
mv "$tmp" "$env"
trap - EXIT
chmod 0600 "$env"
echo "wrote $env (mode $(stat -c %a "$env")):"
sed -nE 's/^([A-Z_]+)=(.*)$/\1 \2/p' "$env" | while read -r k v; do
  case "$k" in
    *PASSWORD*|*SECRET*|*KEY*) echo "  $k length=${#v}" ;;
  esac
done
