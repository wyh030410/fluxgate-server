-- N-old-only fields per user (N3, REVERSE-SOURCE-CONTRACT.md §3): T has no counterpart,
-- so the reverse catch-up must not change them. rollback.sh takes this before the
-- tool (reverse-n-fixed-before.txt) and after it; both must be equal.
-- Columns: user_ref|user_group|subscriptions_fp|model_limits_fp
--   user_group        users.group
--   subscriptions_fp  md5 over plan, status, period and amount_total ("n/a" if this
--                     new-api version has no subscriptions table, "none" without one)
--   model_limits_fp   md5 over every token (deleted ones too) with model limits set:
--                     md5(key), model_limits_enabled, model_limits; "none" otherwise.
--                     Tokens the tool creates from T keys must carry no model limit.
select case when rr.t_user_id is not null then 't:' || rr.t_user_id else 'n:' || u.id end,
  coalesce(u."group", ''),
  case when to_regclass('public.user_subscriptions') is null then 'n/a' else coalesce((xpath('/row/c/text()', query_to_xml(format(
    'select md5(string_agg(plan_id || '':'' || status || '':'' || start_time || '':'' || end_time || '':'' || amount_total, '','' order by id)) as c from user_subscriptions where user_id = %s', u.id),
    false, true, '')))[1]::text, 'none') end,
  coalesce((select md5(string_agg(md5(t.key) || ':' || t.model_limits_enabled || ':' || coalesce(t.model_limits, ''), ',' order by t.id))
              from tokens t where t.user_id = u.id and (t.model_limits_enabled or coalesce(t.model_limits, '') <> '')), 'none')
from users u left join cutover_ro.reverse_registered rr on rr.n_user_id = u.id
  and rr.handover_id = (select h.handover_id from cutover_ro.handover_state h where h.source_instance = 'fluxgate-sub2api-t') order by 1;
