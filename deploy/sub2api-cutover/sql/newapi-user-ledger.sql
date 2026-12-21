-- N-old per-user ledger for the reverse reconciliation (security M3, L1); same key and
-- column order as t-user-ledger.sql. No PII: e-mail only as md5. The e-mail key is the
-- one the importer gives T (README §4.1): the e-mail, or <username>@import.invalid.
-- Columns: email_md5|quota_units|status|enabled_keys_fp|used_quota|consume_log_rows|password
--   quota_units  quota + aff_quota;  status 1 enabled, 2 anything else
--   enabled_keys_fp  md5 over enabled keys "<key>:<expired_time>" (-1 = never)
--   used_quota and consume_log_rows are compared as the change since the seal
--   password     md5(password)
select md5(lower(coalesce(nullif(u.email, ''), u.username || '@import.invalid'))),
  u.quota + u.aff_quota,
  case when u.status = 1 then 1 else 2 end,
  coalesce((select md5(string_agg(t.key || ':' || t.expired_time::text, ',' order by t.key))
              from tokens t where t.user_id = u.id and t.deleted_at is null and t.status = 1), 'none'),
  u.used_quota,
  (select count(*) from logs l where l.user_id = u.id and l.type = 2),
  md5(coalesce(u.password, ''))
from users u where u.deleted_at is null order by 1;
