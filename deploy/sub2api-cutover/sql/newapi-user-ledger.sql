-- N-old per-user ledger for the reverse reconciliation (security M3, L1, N3); same key and
-- column order as t-user-ledger.sql. Key user_ref: 't:<T id>' for users the reverse
-- catch-up created from T registrations (username t2a-<T id>), otherwise 'n:<id>'.
-- Columns: user_ref|quota_units|status|keys_fp|used_quota|consume_log_rows|password
--   quota_units  quota + aff_quota;  status 1 enabled, 2 anything else
--   keys_fp      md5 over ENABLED tokens (status 1, not deleted), same items as T:
--                md5(key):expired_time:quota:group:ip_allow
--                  quota    "unl" (unlimited_quota) or remain_quota
--                  group    token group, or the user's group when empty
--                  ip_allow allow_ips (newline-separated), spaces and commas dropped,
--                           sorted, comma-joined
--   used_quota and consume_log_rows are compared as the change since the seal
--   password     md5(password)
select case when u.username like 't2a-%' then 't:' || substr(u.username, 5) else 'n:' || u.id end,
  u.quota + u.aff_quota,
  case when u.status = 1 then 1 else 2 end,
  coalesce((select md5(string_agg(md5(t.key) || ':' || t.expired_time::text
                 || ':' || case when t.unlimited_quota then 'unl' else t.remain_quota::text end
                 || ':' || coalesce(nullif(t."group", ''), u."group", '')
                 || ':' || coalesce((select string_agg(x, ',' order by x) from regexp_split_to_table(replace(replace(coalesce(t.allow_ips, ''), ' ', ''), ',', ''), E'\n') x where x <> ''), ''),
               ',' order by md5(t.key)))
              from tokens t where t.user_id = u.id and t.deleted_at is null and t.status = 1), 'none'),
  u.used_quota,
  (select count(*) from logs l where l.user_id = u.id and l.type = 2),
  md5(coalesce(u.password, ''))
from users u where u.deleted_at is null order by 1;
