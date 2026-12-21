-- sub2api reconciliation snapshot: counts and totals only, no PII. Run with psql -At -F '|'.
select 'table', table_name, (xpath('/row/c/text()', query_to_xml(format('select count(*) as c from %I.%I', table_schema, table_name), false, true, '')))[1]::text
  from information_schema.tables where table_schema = 'public' and table_type = 'BASE TABLE' order by table_name;
select 'users.total', count(*)::text from users;
select 'users.not_deleted', count(*)::text from users where deleted_at is null;
select 'users.role.' || role, count(*)::text from users where deleted_at is null group by role order by 1;
select 'users.sum_balance', coalesce(sum(balance), 0)::text from users;
select 'users.sum_frozen_balance', coalesce(sum(frozen_balance), 0)::text from users;
select 'users.negative_balance', count(*)::text from users where balance < 0;
select 'api_keys.status.' || status || case when deleted_at is null then '' else '.deleted' end, count(*)::text from api_keys group by 1 order by 1;
select 'usage_logs.max_id', coalesce(max(id), 0)::text from usage_logs;
select 'usage_logs.max_created_at_utc', coalesce(to_char(max(created_at) at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'), '') from usage_logs;
select 'usage_logs.sum_actual_cost', coalesce(sum(actual_cost), 0)::text from usage_logs;
select 'usage_billing_dedup.count', count(*)::text from usage_billing_dedup;
select 'payment_orders.status.' || status, count(*)::text from payment_orders group by status order by 1;
select 'user_subscriptions.count', count(*)::text from user_subscriptions;
select 'users.sum_total_recharged', coalesce(sum(total_recharged), 0)::text from users;
select 'usage_logs.count', count(*)::text from usage_logs;
select 'billing_usage_entries.count', count(*)::text from billing_usage_entries;
select 'usage_billing_dedup_archive.count', count(*)::text from usage_billing_dedup_archive;
select 'tables.users_pw_backup', (to_regclass('public.users_pw_backup') is not null)::text;
