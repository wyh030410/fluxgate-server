-- T per-user ledger for the reverse reconciliation (security M3, L1). One line per
-- customer (role user, not deleted); no PII: the e-mail only as md5(lower(email)).
-- Columns: email_md5|balance_units|status|enabled_keys_fp|native_usage_units|native_usage_rows|password
--   balance_units       round(balance * 500000)   (new-api quota units, $1 = 500000)
--   status              1 active, 2 anything else (new-api user status)
--   enabled_keys_fp     md5 over the active keys, client value without "sk-", ":" expiry
--                       epoch (-1 = never); "none" without an active key
--   native_usage_*      T's own charges since opening (imported S-old history excluded)
--   password            md5(password_hash), or "import" if never changed on T
select md5(lower(u.email)),
  round(u.balance * 500000)::bigint,
  case when u.status = 'active' then 1 else 2 end,
  coalesce((select md5(string_agg(substr(k.key, 4) || ':' || coalesce(extract(epoch from k.expires_at)::bigint, -1)::text, ',' order by substr(k.key, 4)))
              from api_keys k where k.user_id = u.id and k.deleted_at is null and k.status = 'active' and k.key like 'sk-%'), 'none'),
  coalesce(round((select sum(l.actual_cost) from usage_logs l where l.user_id = u.id and l.request_id not like 's2a-old:%') * 500000)::bigint, 0),
  (select count(*) from usage_logs l where l.user_id = u.id and l.request_id not like 's2a-old:%'),
  case when u.password_hash like '!imported%' then 'import' else md5(u.password_hash) end
from users u where u.role = 'user' and u.deleted_at is null order by 1;
