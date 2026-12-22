#!/usr/bin/env bash
# DRILL STAND-IN for gateway's importer (GATE_IMPORTER). Not for production.
# Implements the release-side contract the real tool must meet (README §4.1):
#  - reads the sealed N-old and S-old databases (read-only transactions), writes T only
#  - every imported record carries its source: notes/name 'new-api:<id>',
#    request_id 's2a-old:<id>' (security G1)
#  - N-old users -> T users, role always 'user' (G3); balance = (quota+aff_quota)/500000
#  - N-old enabled, not deleted keys -> T keys with the same client-visible value
#  - S-old admin identity = T's bootstrap admin (same email); S-old's placeholder
#    balance is NOT carried over
#  - S-old usage_logs -> T usage_logs as records only: no balance change, no
#    usage_billing_dedup / billing_usage_entries rows (G2)
#  - users_pw_backup is never read (excluded)
#  - idempotent: re-running imports nothing twice
#   fake-import.sh import --state <dir>
set -Eeuo pipefail
[ "${1:-}" = import ] || { echo "usage: $0 import --state DIR"; exit 64; }
: "${DOCKER:=docker}" "${NEWAPI_PG:?}" "${SOLD_PG:?}" "${T_PG:?}"
gid=$(cat /root/drill/t-group-id)
# Sources are read in read-only transactions (security L11): cutover.sh passes
# SOURCE_PGOPTIONS='-c default_transaction_read_only=on'.
# With SOURCE_*_DB_USER set (drill: cutover_import_ro, SELECT only) the sources cannot be
# written at all, whatever the session sets (security L11/N5).
nq() { $DOCKER exec -i -e PGOPTIONS="${SOURCE_PGOPTIONS:?}" "$NEWAPI_PG" psql -q -U "${SOURCE_NEWAPI_DB_USER:-root}" -d new-api -At -F $'\t' -v ON_ERROR_STOP=1 "$@"; }
sq() { $DOCKER exec -i -e PGOPTIONS="${SOURCE_PGOPTIONS:?}" "$SOLD_PG" psql -q -U "${SOURCE_SOLD_DB_USER:-sub2api}" -d sub2api -At -F $'\t' -v ON_ERROR_STOP=1 "$@"; }
tq() { $DOCKER exec -i "$T_PG" psql -q -U sub2api -d sub2api -At -F $'\t' -v ON_ERROR_STOP=1 "$@"; }
admin_id=$(tq -c "select id from users where role='admin' and deleted_at is null order by id limit 1")
[ -n "$admin_id" ] || { echo "T has no bootstrap admin"; exit 1; }
sold_admin_email=$(sq -c "select email from users where role='admin' and deleted_at is null order by id limit 1")
[ "$(tq -c "select email from users where id=$admin_id")" = "$sold_admin_email" ] || { echo "G3: T admin is not S-old's admin identity"; exit 1; }

# Login eligibility, fluxgate-authstate/1 (REVERSE-SOURCE-CONTRACT.md §6), before any
# write to T: the interface must be exactly the pinned version and source, and every
# user to import must have exactly one eligibility row with no NULL. Else refuse.
want_v=${AUTHSTATE_VERSION:-fluxgate-authstate/1}; want_s=fluxgate-newapi-n-old
iv=$(nq -c "select version || '|' || source_instance from cutover_source_auth_interface" 2>&1) || { echo "AUTHSTATE REFUSED: interface unreadable ($iv); nothing written to T"; exit 1; }
[ "$iv" = "$want_v|$want_s" ] || { echo "AUTHSTATE REFUSED: interface is '$(printf '%s' "$iv" | tr '\n' ' ')', expected '$want_v|$want_s'; nothing written to T"; exit 1; }
abad=$(nq -c "select string_agg(u.id::text, ',' order by u.id) from users u
  left join lateral (select count(*) as n, bool_and(a.password_eligible is not null and a.totp_enabled is not null and a.oauth_only is not null) as known
                       from cutover_source_auth_state a where a.source_instance = '$want_s' and a.user_id = u.id) x on true
  where u.deleted_at is null and (x.n <> 1 or not coalesce(x.known, false))" 2>&1) || { echo "AUTHSTATE REFUSED: eligibility unreadable ($abad); nothing written to T"; exit 1; }
[ -z "$abad" ] || { echo "AUTHSTATE REFUSED: eligibility missing, duplicated or unknown for N-old users $abad; nothing written to T"; exit 1; }
echo "authstate: interface $iv; every user to import has one known eligibility row"

# Import receipts (REVERSE-SOURCE-CONTRACT.md §2; same table as gateway's
# tools/sub2api-cutover/sql/253_cutover_import_receipts.sql). entity_type 'user' and
# 'key' (source_id = N-old users.id / tokens.id, target_id = T id); source_instance
# RECEIPT_SOURCE_INSTANCE (default new-api, until gateway confirms the value).
RSRC=${RECEIPT_SOURCE_INSTANCE:-new-api}
tq -c "create table if not exists cutover_import_receipts (source_instance text not null, entity_type text not null, source_id bigint not null,
       target_id bigint not null, fingerprint text not null, created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
       primary key (source_instance, entity_type, source_id))" >/dev/null
# (inside the read loops, tq gets </dev/null so docker exec -i cannot swallow the loop's input)
# 1. N-old users (not deleted) -> T, role user
nq -c "select id, coalesce(nullif(email,''), username || '@import.invalid'), username, status, quota + aff_quota from users where deleted_at is null order by id" |
while IFS=$'\t' read -r id email uname st q; do
  tq -c "insert into users(email, password_hash, role, balance, concurrency, status, created_at, updated_at, username, notes)
         select '$email', '!imported-no-password', 'user', round($q::numeric / 500000, 8), 5,
                case when $st = 1 then 'active' else 'disabled' end, now(), now(), '$uname', 'new-api:$id'
         where not exists (select 1 from users where notes = 'new-api:$id')" </dev/null >/dev/null
  tq -c "insert into cutover_import_receipts(source_instance, entity_type, source_id, target_id, fingerprint)
         select '$RSRC', 'user', $id, id, 'drill' from users where notes = 'new-api:$id' on conflict do nothing" </dev/null >/dev/null
done
# 2. N-old enabled, not deleted keys -> T (same client-visible value sk-<key>)
nq -c "select t.id, t.user_id, t.key, t.name from tokens t join users u on u.id = t.user_id where t.deleted_at is null and u.deleted_at is null and t.status = 1 order by t.id" |
while IFS=$'\t' read -r tid uid key name; do
  tq -c "insert into api_keys(user_id, key, name, group_id, status, created_at, updated_at, quota, quota_used)
         select u.id, 'sk-$key', 'new-api:$tid $name', $gid, 'active', now(), now(), 0, 0
         from users u where u.notes = 'new-api:$uid'
         on conflict (key) do nothing" </dev/null >/dev/null
  tq -c "insert into cutover_import_receipts(source_instance, entity_type, source_id, target_id, fingerprint)
         select '$RSRC', 'key', $tid, id, 'drill' from api_keys where key = 'sk-$key' on conflict do nothing" </dev/null >/dev/null
done
# 3. S-old history usage -> T as records (owner: T admin; a disabled history key)
hk=$(tq -c "select id from api_keys where name = 's2a-old: history (disabled)' order by id limit 1")
[ -n "$hk" ] || hk=$(tq -c "insert into api_keys(user_id, key, name, group_id, status, created_at, updated_at, quota, quota_used)
            values ($admin_id, 'history-s2a-old-' || md5(random()::text), 's2a-old: history (disabled)', $gid, 'disabled', now(), now(), 0, 0)
            returning id")
acc=$(tq -c "select id from accounts where deleted_at is null order by id limit 1")
if [ "$(tq -c "select count(*) from usage_logs where request_id like 's2a-old:%'")" = 0 ]; then
  sq -c "copy (select 's2a-old:' || id, model, input_tokens, output_tokens, cache_creation_tokens, cache_read_tokens,
                      input_cost, output_cost, cache_creation_cost, cache_read_cost, total_cost, actual_cost,
                      stream, duration_ms, created_at, rate_multiplier, billing_type
               from usage_logs order by id) to stdout with (format csv)" |
  tq -c "create temp table h(request_id text, model text, input_tokens int, output_tokens int, cache_creation_tokens int, cache_read_tokens int,
           input_cost numeric, output_cost numeric, cache_creation_cost numeric, cache_read_cost numeric, total_cost numeric, actual_cost numeric,
           stream bool, duration_ms int, created_at timestamptz, rate_multiplier numeric, billing_type smallint);
         copy h from stdin with (format csv);
         insert into usage_logs(user_id, api_key_id, account_id, group_id, request_id, model, input_tokens, output_tokens, cache_creation_tokens,
           cache_read_tokens, input_cost, output_cost, cache_creation_cost, cache_read_cost, total_cost, actual_cost, stream, duration_ms,
           created_at, rate_multiplier, billing_type)
         select $admin_id, $hk, $acc, $gid, request_id, model, input_tokens, output_tokens, cache_creation_tokens, cache_read_tokens,
           input_cost, output_cost, cache_creation_cost, cache_read_cost, total_cost, actual_cost, stream, duration_ms, created_at,
           rate_multiplier, billing_type from h;" >/dev/null
fi
echo "import done: T users $(tq -c "select count(*) from users where notes like 'new-api:%'"), keys $(tq -c "select count(*) from api_keys where name like 'new-api:%'"), history $(tq -c "select count(*) from usage_logs where request_id like 's2a-old:%'")"
