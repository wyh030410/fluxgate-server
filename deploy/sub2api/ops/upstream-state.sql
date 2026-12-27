-- Can the service answer at all? Used by ops/monitor.sh (read-only, as sub2api_backup). One row of four
-- t/f values: no names, ids, addresses or messages leave the database.
--   1 an active group with accounts has none that is switched on (active, schedulable, not expired)
--   2 an account is in status error
--   3 an active group has switched-on accounts, but each of them is rate limited, overloaded or paused
--     for more than 5 minutes from now (a shorter pause is normal and ends by itself)
--   4 an account in use has no proxy, or its proxy is deleted, not active or expired
-- 1 and 3 never hold for the same group. Apart from the 5 minutes the rules follow
-- Account.IsSchedulable of sub2api.
with a as (
  select id, status, proxy_id,
         status = 'active' and schedulable
           and not (auto_pause_on_expired and expires_at is not null and expires_at <= now()) as usable,
         coalesce(greatest(rate_limit_reset_at, overload_until, temp_unschedulable_until)
             > now() + interval '5 minutes', false) as paused
  from accounts where deleted_at is null
), g as (
  select bool_or(a.usable) as usable, bool_or(a.usable and not a.paused) as free
  from groups gr join account_groups ag on ag.group_id = gr.id join a on a.id = ag.account_id
  where gr.deleted_at is null and gr.status = 'active' group by gr.id
)
select exists (select 1 from g where not usable),
       exists (select 1 from a where status = 'error'),
       exists (select 1 from g where usable and not free),
       exists (select 1 from a left join proxies p on p.id = a.proxy_id and p.deleted_at is null
               where a.status in ('active', 'error')
                 and (p.id is null or p.status <> 'active' or p.expires_at <= now()));
