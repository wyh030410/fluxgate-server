-- T per-user ledger for the reverse reconciliation (security M3, L1, N3). One line per
-- customer (role user, not deleted). Key: user_ref (REVERSE-SOURCE-CONTRACT.md §2):
-- 'n:<N-old users.id>' for imported customers (importer receipt, or users.notes
-- 'new-api:<id>'), 't:<T users.id>' for customers registered on T. No PII.
-- Columns: user_ref|balance_units|status|keys_fp|native_usage_units|native_usage_rows|password
--   balance_units   round(balance * 500000)   (new-api quota units, $1 = 500000)
--   status          1 active, 2 anything else (new-api user status)
--   keys_fp         md5 over the customer's ENABLED keys, every format (custom keys too,
--                   N3), one item per key, sorted:
--                   md5(value without a leading "sk-"):expiry:quota:group:ip_allow
--                     expiry   epoch seconds, -1 = never
--                     quota    "unl" (quota 0) or remaining units round((quota-quota_used)*500000)
--                     group    group name
--                     ip_allow IP allow-list, sorted, comma-joined
--                   "none" without an enabled key. A key revoked or disabled on T leaves
--                   the set, so it must leave N-old's set too (N3 revocation).
--   native_usage_*  T's own charges since opening (imported S-old history excluded)
--   password        md5(password_hash), or "import" if never changed on T
select case when ref.nid is not null then 'n:' || ref.nid else 't:' || u.id end,
  round(u.balance * 500000)::bigint,
  case when u.status = 'active' then 1 else 2 end,
  coalesce((select md5(string_agg(md5(case when k.key like 'sk-%' then substr(k.key, 4) else k.key end)
                 || ':' || coalesce(extract(epoch from k.expires_at)::bigint, -1)::text
                 || ':' || case when coalesce(k.quota, 0) = 0 then 'unl' else greatest(round((k.quota - coalesce(k.quota_used, 0)) * 500000)::bigint, 0)::text end
                 || ':' || coalesce(g.name, '')
                 || ':' || coalesce((select string_agg(x, ',' order by x) from jsonb_array_elements_text(coalesce(k.ip_whitelist::jsonb, '[]'::jsonb)) x), ''),
               ',' order by md5(case when k.key like 'sk-%' then substr(k.key, 4) else k.key end)))
              from api_keys k left join groups g on g.id = k.group_id
             where k.user_id = u.id and k.deleted_at is null and k.status = 'active'), 'none'),
  coalesce(round((select sum(l.actual_cost) from usage_logs l where l.user_id = u.id and l.request_id not like 's2a-old:%') * 500000)::bigint, 0),
  (select count(*) from usage_logs l where l.user_id = u.id and l.request_id not like 's2a-old:%'),
  case when u.password_hash like '!imported%' or u.password_hash = 'cutover-login-disabled' then 'import' else md5(u.password_hash) end
from users u
cross join lateral (select coalesce(
    (select r.source_id from cutover_import_receipts r where r.entity_type = 'user' and r.target_id = u.id order by r.source_id limit 1),
    substring(u.notes from '^new-api:([0-9]+)$')::bigint) as nid) ref
where u.role = 'user' and u.deleted_at is null order by 1;
