-- new-api reconciliation snapshot: counts and totals only, no PII. Run with psql -At -F '|'.
select 'table', table_name, (xpath('/row/c/text()', query_to_xml(format('select count(*) as c from %I.%I', table_schema, table_name), false, true, '')))[1]::text
  from information_schema.tables where table_schema = 'public' and table_type = 'BASE TABLE' order by table_name;
select 'users.total', count(*)::text from users;
select 'users.active_not_deleted', count(*)::text from users where deleted_at is null and status = 1;
select 'users.deleted', count(*)::text from users where deleted_at is not null;
select 'users.role_ge_10', count(*)::text from users where role >= 10;
select 'users.sum_quota', coalesce(sum(quota), 0)::text from users;
select 'users.sum_used_quota', coalesce(sum(used_quota), 0)::text from users;
select 'users.sum_aff_quota', coalesce(sum(aff_quota), 0)::text from users;
select 'users.negative_quota', count(*)::text from users where quota < 0;
select 'users.oidc_bound', count(*)::text from users where coalesce(oidc_id, '') <> '';
select 'tokens.status.' || status || case when deleted_at is null then '' else '.deleted' end, count(*)::text from tokens group by 1 order by 1;
select 'tokens.sum_remain_quota', coalesce(sum(remain_quota), 0)::text from tokens where deleted_at is null;
select 'tokens.sum_used_quota', coalesce(sum(used_quota), 0)::text from tokens;
select 'logs.max_id', coalesce(max(id), 0)::text from logs;
select 'logs.max_created_at_utc', coalesce(to_char(to_timestamp(max(created_at)) at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'), '') from logs;
select 'logs.type.' || type, count(*)::text from logs group by type order by 1;
select 'logs.sum_quota_consume', coalesce(sum(quota), 0)::text from logs where type = 2;
select 'top_ups.status.' || coalesce(status, ''), count(*)::text from top_ups group by status order by 1;
select 'quota_data.sum_quota', coalesce(sum(quota), 0)::text from quota_data;
-- Content fingerprints (security L1/M3): md5 over the security-relevant columns of
-- users and tokens (status, quota, expiry, e-mail, password, group). N-old is sealed
-- whenever these are compared, so they must not change at all. Hashes only.
select 'users.fp', coalesce(md5(string_agg(jsonb_build_array(j->'id', j->'username', j->'password', j->'email', j->'role', j->'status', j->'quota',
  j->'used_quota', j->'aff_quota', j->'group', j->'deleted_at')::text, ',' order by (j->>'id')::bigint)), '-')
  from (select to_jsonb(t) j from users t) x;
select 'tokens.fp', coalesce(md5(string_agg(jsonb_build_array(j->'id', j->'user_id', md5(j->>'key'), j->'status', j->'remain_quota', j->'unlimited_quota',
  j->'used_quota', j->'expired_time', j->'model_limits_enabled', j->'model_limits', j->'group', j->'deleted_at')::text, ',' order by (j->>'id')::bigint)), '-')
  from (select to_jsonb(t) j from tokens t) x;
