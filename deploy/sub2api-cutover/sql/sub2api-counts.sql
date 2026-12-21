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
-- Content fingerprints (security L1): an md5 over the security-relevant columns of
-- every row, so that a change that leaves counts and totals equal (a user disabled
-- or banned, an e-mail or password changed, a key's quota, expiry, group or IP list
-- changed, a group's or account's configuration changed, two opposite balance
-- adjustments) still changes the watermark. Columns that change on reads or logins
-- only (last_login_at, last_used_at, updated_at, runtime scheduling state) are left
-- out, so a login does not block a rollback. Built from to_jsonb(row) so a column
-- missing in another version gives null instead of an error. Hashes only, no PII.
select 'users.fp', coalesce(md5(string_agg(jsonb_build_array(j->'id', j->'email', j->'password_hash', j->'role', j->'status', j->'balance',
  j->'frozen_balance', j->'concurrency', j->'rpm_limit', j->'totp_enabled', j->'restrict_public_groups', j->'deleted_at', j->'notes')::text, ',' order by (j->>'id')::bigint)), '-')
  from (select to_jsonb(t) j from users t) x;
select 'api_keys.fp', coalesce(md5(string_agg(jsonb_build_array(j->'id', j->'user_id', md5(j->>'key'), j->'group_id', j->'status', j->'quota',
  j->'quota_used', j->'expires_at', j->'ip_whitelist', j->'ip_blacklist', j->'rate_limit_5h', j->'rate_limit_1d', j->'rate_limit_7d', j->'deleted_at')::text,
  ',' order by (j->>'id')::bigint)), '-')
  from (select to_jsonb(t) j from api_keys t) x;
select 'groups.fp', coalesce(md5(string_agg((j - array['updated_at'])::text, ',' order by (j->>'id')::bigint)), '-')
  from (select to_jsonb(t) j from groups t) x;
select 'accounts.fp', coalesce(md5(string_agg(jsonb_build_array(j->'id', j->'name', j->'platform', j->'type', md5(coalesce(j->>'credentials', '')),
  j->'proxy_id', j->'concurrency', j->'priority', j->'rate_multiplier', j->'status', j->'schedulable', j->'expires_at', j->'deleted_at')::text,
  ',' order by (j->>'id')::bigint)), '-')
  from (select to_jsonb(t) j from accounts t) x;
select 'user_subscriptions.fp', coalesce(md5(string_agg((j - array['updated_at'])::text, ',' order by (j->>'id')::bigint)), '-')
  from (select to_jsonb(t) j from user_subscriptions t) x;
select 'user_allowed_groups.fp', coalesce(md5(string_agg(t::text, ',' order by t::text)), '-') from user_allowed_groups t;
