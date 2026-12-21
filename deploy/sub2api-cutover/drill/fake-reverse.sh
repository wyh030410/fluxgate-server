#!/usr/bin/env bash
# DRILL STAND-IN for gateway's reverse catch-up tool (GATE_REVERSE_TOOL, security
# M3). Not for production. Implements the release-side contract the real tool
# must meet (README §5.2), so rollback.sh's second half can run end to end:
#  - called by rollback.sh in state new_frozen, T's app sealed, N-old's app sealed
#  - reads T read-only (read-only transactions), writes N-old's database only,
#    never touches S-old
#  - carries T's changes since opening back to N-old, per customer:
#      balance (quota + aff_quota = round(T balance * 500000)), status, e-mail,
#      password (only if changed on T), deletion; keys: status and expiry of
#      imported keys, keys created on T; T's own charges as consume logs
#      (type 2, request_id "reverse:<T request_id>") and as used quota
#  - users registered on T are created in N-old (username t2a-<T id>)
#  - idempotent: the first run records N-old's used quota per user before any
#    write (reverse-stub-base.tsv); every value is then written absolutely and
#    inserts are keyed (username, key, request_id), so a re-run converges
#  - one transaction on N-old
# Not covered (gateway): limited keys' remaining quota (GATE_LIMITED_KEYS),
# subscriptions, payment orders, top-ups, redeem codes, affiliate ledger.
#   fake-reverse.sh catch-up --state <dir>
set -Eeuo pipefail
[ "${1:-}" = catch-up ] && [ "${2:-}" = --state ] && [ -d "${3:-}" ] || { echo "usage: $0 catch-up --state DIR"; exit 64; }
state=$3
: "${DOCKER:=docker}" "${NEWAPI_PG:?}" "${T_PG:?}"
nq() { $DOCKER exec -i "$NEWAPI_PG" psql -q -U root -d new-api -At -F $'\t' -v ON_ERROR_STOP=1 "$@"; }
tq() { $DOCKER exec -i -e PGOPTIONS='-c default_transaction_read_only=on' "$T_PG" psql -q -U sub2api -d sub2api -At -v ON_ERROR_STOP=1 "$@"; }
base="$state/reverse-stub-base.tsv"
if [ ! -s "$base" ]; then nq -c "select id, used_quota from users" > "$base.tmp"; mv -f "$base.tmp" "$base"; fi
{
  echo "begin;"
  echo "create temp table base(id bigint, used bigint); copy base from stdin;"
  cat "$base"; echo '\.'
  echo "create temp table tu(tid bigint, nid text, email text, username text, pw text, units bigint, status int, deleted bool, usage_units bigint);"
  echo "copy tu from stdin with (format csv);"
  tq -c "copy (select u.id, coalesce(substring(u.notes from '^new-api:([0-9]+)\$'), ''), u.email, u.username,
                      case when u.password_hash like '!imported%' then '' else u.password_hash end,
                      round(u.balance * 500000)::bigint, case when u.status = 'active' then 1 else 2 end, u.deleted_at is not null,
                      coalesce(round((select sum(l.actual_cost) from usage_logs l where l.user_id = u.id and l.request_id not like 's2a-old:%') * 500000)::bigint, 0)
                 from users u where u.role = 'user' order by u.id) to stdout with (format csv)" </dev/null
  echo '\.'
  echo "create temp table tk(tid bigint, tuid bigint, ntid text, key text, status int, exp bigint); copy tk from stdin with (format csv);"
  tq -c "copy (select k.id, k.user_id, coalesce(substring(k.name from '^new-api:([0-9]+) '), ''), substr(k.key, 4),
                      case when k.status = 'active' and k.deleted_at is null then 1 else 2 end,
                      coalesce(extract(epoch from k.expires_at)::bigint, -1)
                 from api_keys k join users u on u.id = k.user_id where u.role = 'user' and k.key like 'sk-%' order by k.id) to stdout with (format csv)" </dev/null
  echo '\.'
  echo "create temp table tl(rid text, tuid bigint, tkid bigint, model text, inp bigint, outp bigint, units bigint, stream bool, at bigint); copy tl from stdin with (format csv);"
  tq -c "copy (select l.request_id, l.user_id, l.api_key_id, l.model, l.input_tokens, l.output_tokens, round(l.actual_cost * 500000)::bigint,
                      l.stream, extract(epoch from l.created_at)::bigint
                 from usage_logs l join users u on u.id = l.user_id where u.role = 'user' and l.request_id not like 's2a-old:%' order by l.id) to stdout with (format csv)" </dev/null
  echo '\.'
  cat <<'SQL'
-- users registered on T
insert into users(username, password, display_name, role, status, email, quota, used_quota, "group", created_at, aff_code)
  select 't2a-' || tu.tid, coalesce(nullif(tu.pw, ''), '!reverse-no-password'), tu.username, 1, tu.status, tu.email, tu.units, tu.usage_units,
         'default', extract(epoch from now())::bigint, 't2a' || tu.tid
    from tu where tu.nid = '' and not tu.deleted and not exists (select 1 from users u where u.username = 't2a-' || tu.tid);
update tu set nid = (select u.id::text from users u where u.username = 't2a-' || tu.tid) where nid = '';
delete from tu where nid is null;
-- every customer, absolutely
update users u set quota = tu.units - coalesce(u.aff_quota, 0), status = tu.status,
       used_quota = coalesce(b.used, 0) + tu.usage_units,
       password = case when tu.pw <> '' then tu.pw else u.password end,
       email = case when tu.email like '%@import.invalid' then u.email else tu.email end,
       deleted_at = case when tu.deleted then coalesce(u.deleted_at, now()) else null end
  from tu left join base b on b.id = tu.nid::bigint where u.id = tu.nid::bigint;
-- keys: imported (status, expiry) and created on T (inserted once)
update tokens t set status = tk.status, expired_time = tk.exp from tk where tk.ntid <> '' and t.id = tk.ntid::bigint;
insert into tokens(user_id, key, status, name, created_time, accessed_time, expired_time, remain_quota, unlimited_quota, "group")
  select tu.nid::bigint, tk.key, tk.status, 't2a:' || tk.tid, extract(epoch from now())::bigint, extract(epoch from now())::bigint, tk.exp, 0, true, ''
    from tk join tu on tu.tid = tk.tuid where tk.ntid = '' and not exists (select 1 from tokens t where t.key = tk.key);
update tokens t set status = tk.status, expired_time = tk.exp from tk where tk.ntid = '' and t.key = tk.key;
-- T's own charges as consume logs (once per T request)
insert into logs(user_id, created_at, type, content, username, token_name, model_name, quota, prompt_tokens, completion_tokens,
                 use_time, is_stream, channel_id, token_id, "group", request_id, other)
  select tu.nid::bigint, tl.at, 2, 'reverse catch-up from T', u.username, coalesce(tok.name, ''), tl.model, tl.units, tl.inp, tl.outp,
         0, tl.stream, 1, coalesce(tok.id, 0), 'default', 'reverse:' || tl.rid, ''
    from tl join tu on tu.tid = tl.tuid join users u on u.id = tu.nid::bigint
    left join tk on tk.tid = tl.tkid left join tokens tok on tok.key = tk.key
   where not exists (select 1 from logs l where l.request_id = 'reverse:' || tl.rid);
select 'reverse catch-up: customers ' || (select count(*) from tu) || ', keys ' || (select count(*) from tk)
       || ', T charges ' || (select count(*) from tl) || ', N-old reverse logs ' || (select count(*) from logs where request_id like 'reverse:%');
commit;
SQL
} | nq
