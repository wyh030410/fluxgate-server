#!/usr/bin/env bash
# DRILL STAND-IN for gateway's reverse catch-up tool (GATE_REVERSE_TOOL, security
# M3, N3). Not for production. Implements the release-side contract the real tool
# must meet (REVERSE-SOURCE-CONTRACT.md), so rollback.sh's second half can run end
# to end and the drill can show that leaving out any N3 item fails reconciliation:
#  - `capabilities`: one covers=<field> line per N3 field (contract §3, §4)
#  - `catch-up --state DIR`: called by rollback.sh in state new_frozen, T's app
#    sealed, N-old's app sealed; reads T read-only, writes N-old only, never S-old
#  - carries T's changes since opening back to N-old, per customer (user_ref, §2):
#      balance, status, e-mail, password (only if changed on T), deletion; every
#      key of every format (custom keys too): enabled/revoked, expiry, quota
#      (unlimited or remaining units), group name, IP allow-list; keys and users
#      created on T; T's own charges as consume logs (type 2, request_id
#      "reverse:<T request_id>") and as used quota
#  - T-only fields (concurrency, RPM, allowed groups, subscriptions, platform
#    quotas, key blocklist and 5h/1d/7d limits): rollback.sh refuses before the
#    tool if T changed them; the stub never writes N-old-only fields (model limits,
#    users.group, N-old subscriptions)
#  - mapping by stable ids only (QA H2): which N-old user a T user is comes from
#    cutover_ro.reverse_scope (written by rollback.sh from T's import receipts for
#    REVERSE_HANDOVER_ID); a customer registered on T is created only through
#    cutover_ro.register_t_user(), which records the id pair. No username or notes
#    lookup. T users outside the scope (admins, root) are not touched.
#  - row-level security (QA H1): as the writer it sees only the scope's rows
#  - idempotent: the first run records N-old's used quota per user before any write
#    (reverse-stub-base.tsv); every value is written absolutely and inserts are keyed
#    (register_t_user's ledger, key value, request_id), so a re-run converges
#  - one transaction on N-old
#  - least privilege (gateway / QA re-check): reads T only through the cutover_ro.t_*
#    views as cutover_catchup_ro, writes N-old only as cutover_reverse_writer
#    (column grants, sql/reverse-source-nold.sql)
# Drill switches (counterexamples, never set by rollback.sh):
#   FAKE_REVERSE_SKIP=item[,item]   leave an item out: user_status, user_balance,
#       usage_charges, key_value_custom, key_revocation, key_expiry, key_quota,
#       key_group, key_ip_allowlist
#       user_registration (a customer registered on T is not created on N-old)
#   FAKE_REVERSE_BREAK=item         write something wrong: quota_lower (a limited key
#       gets 1 unit less than T has), extra_key (an extra enabled key on N-old),
#       and two writes the writer role cannot make (column grants):
#       key_model_limits, user_group
#   FAKE_REVERSE_NOLD_USER          N-old role (default cutover_reverse_writer; the
#       drill passes the owner only to show release's own checks catch the two
#       forbidden writes even without the grants)
#   FAKE_REVERSE_UNDECLARE=field    leave one field out of `capabilities`
#   FAKE_REVERSE_PAUSE=seconds      sleep at the start of catch-up (drill N1 kills
#       rollback.sh while release's catch-up session is open)
#   NEWAPI_DB                       N-old database name (default new-api; the drill
#                                   points it at a scratch copy for counterexamples)
#   fake-reverse.sh capabilities | catch-up --state <dir>
set -Eeuo pipefail
FIELDS="source_reader user_balance user_status user_password user_email user_deletion user_registration usage_charges key_value key_revocation key_expiry key_quota key_group key_ip_allowlist key_limits_t_only key_model_limits user_group user_concurrency user_rpm user_subscriptions user_platform_quotas"
if [ "${1:-}" = capabilities ]; then
  for f in $FIELDS; do [ "$f" = "${FAKE_REVERSE_UNDECLARE:-}" ] || echo "covers=$f"; done; exit 0
fi
[ "${1:-}" = catch-up ] && [ "${2:-}" = --state ] && [ -d "${3:-}" ] || { echo "usage: $0 capabilities | catch-up --state DIR"; exit 2; }
state=$3
[ -n "${FAKE_REVERSE_PAUSE:-}" ] && sleep "$FAKE_REVERSE_PAUSE"
hid=${REVERSE_HANDOVER_ID:-}
printf '%s' "$hid" | grep -qE '^[0-9A-Za-z-]+$' || { echo "refused: REVERSE_HANDOVER_ID missing or malformed"; exit 3; }
: "${DOCKER:=docker}" "${NEWAPI_PG:?}" "${T_PG:?}" "${NEWAPI_DB:=new-api}"
skip() { case ",${FAKE_REVERSE_SKIP:-}," in *",$1,"*) return 0 ;; *) return 1 ;; esac; }
brk() { [ "${FAKE_REVERSE_BREAK:-}" = "$1" ]; }
nq() { $DOCKER exec -i "$NEWAPI_PG" psql -q -U "${FAKE_REVERSE_NOLD_USER:-cutover_reverse_writer}" -d "$NEWAPI_DB" -At -F $'\t' -v ON_ERROR_STOP=1 "$@"; }
tq() { $DOCKER exec -i "$T_PG" psql -q -U cutover_catchup_ro -d sub2api -At -v ON_ERROR_STOP=1 "$@"; }
base="${REVERSE_OUT_DIR:-$state}/reverse-stub-base.tsv"; mkdir -p "$(dirname "$base")"
if [ ! -s "$base" ]; then nq -c "select id, used_quota from users" > "$base.tmp"; mv -f "$base.tmp" "$base"; fi
{
  echo "begin;"
  echo "create temp table base(id bigint, used bigint); copy base from stdin;"
  cat "$base"; echo '\.'
  echo "create temp table tu(tid bigint, nid text, email text, username text, pw text, units bigint, status int, deleted bool, usage_units bigint);"
  echo "copy tu from stdin with (format csv);"
  tq -c "copy (select u.t_user_id, '', u.email, u.username, coalesce(u.password_hash_if_changed, ''),
                      u.balance_units, case when u.enabled then 1 else 2 end, u.deleted, u.native_usage_units
                 from t_users u where u.role = 'user' order by u.t_user_id) to stdout with (format csv)" </dev/null
  echo '\.'
  echo "create temp table tk(tid bigint, tuid bigint, ntid text, key text, custom bool, status int, exp bigint, unl bool, remain bigint, grp text, ips text);"
  echo "copy tk from stdin with (format csv);"
  tq -c "copy (select k.t_key_id, k.t_user_id, coalesce(k.n_token_id::text, ''), k.key_value, k.key_format = 'custom',
                      case when k.enabled then 1 else 2 end, k.expires_epoch, k.quota_mode = 'unlimited', coalesce(k.remain_units, 0),
                      coalesce(k.group_name, ''), replace(k.ip_allow, ',', E'\n')
                 from t_keys k join t_users u on u.t_user_id = k.t_user_id where u.role = 'user' order by k.t_key_id) to stdout with (format csv)" </dev/null
  echo '\.'
  echo "create temp table tl(rid text, tuid bigint, tkid bigint, model text, inp bigint, outp bigint, units bigint, stream bool, at bigint); copy tl from stdin with (format csv);"
  tq -c "copy (select l.request_id, l.t_user_id, l.t_key_id, l.model, l.input_tokens, l.output_tokens, l.cost_units, l.stream, l.created_epoch
                 from t_usage l join t_users u on u.t_user_id = l.t_user_id where u.role = 'user' order by l.created_epoch, l.request_id) to stdout with (format csv)" </dev/null
  echo '\.'
  # drill counterexamples: drop the item from T's side before it is applied
  skip key_value_custom && echo "delete from tk where custom;"
  skip usage_charges && echo "delete from tl; update tu set usage_units = 0;"
  # the mapping: release's scope for this handover, by id only
  echo "create temp table sc as select t_user_id as tid, n_user_id as nid from cutover_ro.reverse_scope where handover_id = '$hid';"
  echo "create temp table oos as select tid from tu where tid not in (select tid from sc);"
  echo "delete from tu where tid in (select tid from oos);"
  echo "update tu set nid = sc.nid::text from sc where sc.tid = tu.tid and sc.nid is not null;"
  skip user_registration && echo "delete from tu where nid = '';"
  cat <<SQL
-- customers registered on T: only through register_t_user (ledger by id pair)
update tu set nid = cutover_ro.register_t_user('$hid', tu.tid, tu.username, tu.pw, tu.username, tu.status, tu.email, tu.units, tu.usage_units)::text
  where tu.nid = '' and not tu.deleted;
delete from tu where nid = '';
SQL
  echo "update users u set"
  skip user_balance && echo "  quota = u.quota," || echo "  quota = tu.units - coalesce(u.aff_quota, 0),"
  skip user_status && echo "  status = u.status," || echo "  status = tu.status,"
  echo "  used_quota = coalesce(b.used, 0) + tu.usage_units,"
  echo "  deleted_at = case when tu.deleted then coalesce(u.deleted_at, now()) else null end"
  echo "  from tu left join base b on b.id = tu.nid::bigint where u.id = tu.nid::bigint;"
  # password and e-mail only where T has a value to carry (the writer cannot read them)
  echo "update users u set password = tu.pw from tu where u.id = tu.nid::bigint and tu.pw <> '';"
  echo "update users u set email = tu.email from tu where u.id = tu.nid::bigint and tu.email not like '%@import.invalid';"
  # keys: imported (by N-old token id) and created on T (by key value, inserted once)
  sets=""
  skip key_revocation || sets="$sets, status = tk.status"
  skip key_expiry || sets="$sets, expired_time = tk.exp"
  skip key_quota || sets="$sets, unlimited_quota = tk.unl, remain_quota = case when tk.unl then t.remain_quota else tk.remain end"
  skip key_group || sets="$sets, \"group\" = tk.grp"
  skip key_ip_allowlist || sets="$sets, allow_ips = tk.ips"
  sets=${sets#, }; [ -n "$sets" ] || sets="remain_quota = t.remain_quota"
  echo "update tokens t set $sets from tk join tu on tu.tid = tk.tuid where tk.ntid <> '' and t.id = tk.ntid::bigint and t.user_id = tu.nid::bigint;"
  cat <<'SQL'
insert into tokens(user_id, key, status, name, created_time, accessed_time, expired_time, remain_quota, unlimited_quota, "group", allow_ips)
  select tu.nid::bigint, tk.key, tk.status, 't2a:' || tk.tid, extract(epoch from now())::bigint, extract(epoch from now())::bigint, tk.exp,
         tk.remain, tk.unl, tk.grp, tk.ips
    from tk join tu on tu.tid = tk.tuid where tk.ntid = '' and not exists (select 1 from tokens t where t.key = tk.key);
SQL
  echo "update tokens t set $sets from tk where tk.ntid = '' and t.key = tk.key;"
  cat <<'SQL'
-- T's own charges as consume logs (once per T request)
insert into logs(user_id, created_at, type, content, username, token_name, model_name, quota, prompt_tokens, completion_tokens,
                 use_time, is_stream, channel_id, token_id, "group", request_id, other)
  select tu.nid::bigint, tl.at, 2, 'reverse catch-up from T', u.username, coalesce(tok.name, ''), tl.model, tl.units, tl.inp, tl.outp,
         0, tl.stream, 1, coalesce(tok.id, 0), 'default', 'reverse:' || tl.rid, ''
    from tl join tu on tu.tid = tl.tuid join users u on u.id = tu.nid::bigint
    left join tk on tk.tid = tl.tkid left join tokens tok on tok.key = tk.key
   where not exists (select 1 from logs l where l.request_id = 'reverse:' || tl.rid);
SQL
  brk quota_lower && echo "update tokens t set remain_quota = greatest(tk.remain - 1, 0) from tk where not tk.unl and tk.remain > 0 and t.key = tk.key;"
  brk extra_key && echo "insert into tokens(user_id, key, status, name, created_time, accessed_time, expired_time, remain_quota, unlimited_quota, \"group\", allow_ips) select tu.nid::bigint, 'fgextra' || tu.tid, 1, 'extra', 0, 0, -1, 0, true, 'default', '' from tu where tu.nid <> '' order by tu.tid limit 1;"
  brk key_model_limits && echo "update tokens t set model_limits_enabled = true, model_limits = 'drill-model' from tk where tk.ntid <> '' and t.id = tk.ntid::bigint;"
  brk user_group && echo "update users u set \"group\" = 'vip' from tu where u.id = tu.nid::bigint;"
  cat <<'SQL'
select 'reverse_users=' || (select count(*) from tu);
select 'reverse_out_of_scope=' || (select count(*) from oos);
select 'reverse_keys=' || (select count(*) from tk);
select 'reverse_charges=' || (select count(*) from tl);
select 'reverse_logs_total=' || (select count(*) from logs where request_id like 'reverse:%');
commit;
SQL
} | nq
echo "changed=see reverse_logs_total; handover_id=${REVERSE_HANDOVER_ID:-}"
