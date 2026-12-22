-- T-only fields per customer (N3, REVERSE-SOURCE-CONTRACT.md §3): N-old cannot hold
-- them, so the reverse catch-up cannot carry them back. cutover.sh open saves this
-- as t-open-fixed.txt; rollback.sh requires T to be unchanged since then, and a
-- customer registered on T to carry the defaults (first line "*default*").
-- Columns: user_ref|concurrency|rpm_limit|allowed_groups|subscriptions_fp|platform_quotas_fp|key_limits_fp
--   allowed_groups      names of the exclusive groups granted, sorted ("-" none)
--   subscriptions_fp    md5 over group, status, start and expiry of not-deleted
--                       subscriptions (usage counters excluded); "none" without one
--   platform_quotas_fp  md5 over platform and day/week/month limits; "none"
--   key_limits_fp       md5 over every not-deleted key with an IP blocklist or a
--                       5h/1d/7d limit set; "none" when no key has one
select '*default*',
  coalesce((select value from settings where key = 'default_concurrency'), '5'),
  coalesce((select value from settings where key = 'default_user_rpm_limit'), '0'),
  '-', 'none', 'none', 'none'
union all
select * from (
select case when ref.nid is not null then 'n:' || ref.nid else 't:' || u.id end,
  u.concurrency::text, coalesce(u.rpm_limit, 0)::text,
  coalesce((select string_agg(g.name, ',' order by g.name) from user_allowed_groups a join groups g on g.id = a.group_id where a.user_id = u.id), '-'),
  coalesce((select md5(string_agg(coalesce(g.name, s.group_id::text) || ':' || s.status || ':' || extract(epoch from s.starts_at)::bigint || ':' || coalesce(extract(epoch from s.expires_at)::bigint, -1),
                                  ',' order by s.id))
              from user_subscriptions s left join groups g on g.id = s.group_id where s.user_id = u.id and s.deleted_at is null), 'none'),
  coalesce((select md5(string_agg(q.platform || ':' || coalesce(q.daily_limit_usd, 0) || ':' || coalesce(q.weekly_limit_usd, 0) || ':' || coalesce(q.monthly_limit_usd, 0), ',' order by q.platform))
              from user_platform_quotas q where q.user_id = u.id), 'none'),
  coalesce((select md5(string_agg(md5(k.key) || ':' || coalesce(k.rate_limit_5h, 0) || ':' || coalesce(k.rate_limit_1d, 0) || ':' || coalesce(k.rate_limit_7d, 0) || ':' || coalesce(k.ip_blacklist::text, '[]'),
                                  ',' order by k.id))
              from api_keys k where k.user_id = u.id and k.deleted_at is null
               and (coalesce(k.rate_limit_5h, 0) <> 0 or coalesce(k.rate_limit_1d, 0) <> 0 or coalesce(k.rate_limit_7d, 0) <> 0
                    or coalesce(jsonb_array_length(k.ip_blacklist::jsonb), 0) > 0)), 'none')
from users u
cross join lateral (select (select min(r.source_id) from cutover_import_receipts r
    where r.source_instance = coalesce(nullif(current_setting('cutover.receipt_source_instance', true), ''), 'new-api') and r.entity_type = 'user' and r.target_id = u.id) as nid) ref
where u.role = 'user' and u.deleted_at is null order by 1) x;
