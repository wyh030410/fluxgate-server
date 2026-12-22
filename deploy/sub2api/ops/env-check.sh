#!/usr/bin/env bash
# Check a decrypted .env backup without printing any value. Run on the owner's workstation:
#   gpg -d sub2api-<ts>-<label>.env.gpg | bash ops/env-check.sh
# Prints the number of variables and the names that are set; fails if a required secret is
# missing or empty, or if TOTP_ENCRYPTION_KEY is not 64 hex characters (a different key makes
# every user's 2FA secret undecryptable after a restore). Values stay in this process only.
set -euo pipefail
required="SUB2API_IMAGE PG_SUPERUSER_PASSWORD APP_DB_PASSWORD REDIS_PASSWORD JWT_SECRET TOTP_ENCRYPTION_KEY ADMIN_EMAIL ADMIN_PASSWORD UPSTREAM_HOSTS BACKUP_GPG_FPR"
declare -A val=()
n=0
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in ''|\#*) continue ;; esac
  k=${line%%=*}; [[ "$k" =~ ^[A-Z][A-Z0-9_]*$ ]] || continue
  val[$k]=${line#*=}; n=$((n+1))
done
echo "variables: $n"
echo "names: $(printf '%s\n' "${!val[@]}" | sort | tr '\n' ' ')"
bad=0
for k in $required; do
  [ -n "${val[$k]:-}" ] || { echo "MISSING or empty: $k"; bad=1; }
done
[[ "${val[TOTP_ENCRYPTION_KEY]:-}" =~ ^[0-9a-f]{64}$ ]] || { echo "TOTP_ENCRYPTION_KEY is not 64 hex characters"; bad=1; }
[ "$bad" = 0 ] && echo "env backup OK" || { echo "env backup FAILED"; exit 1; }
