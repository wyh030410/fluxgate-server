-- Unix time of the newest admin or settings change in database sub2api (0 if none).
-- Read by rollback.sh: a full rollback must not silently go back to a snapshot that is older
-- than the current configuration (QA RUNBOOK-PR50 D2). Configuration tables only; usage,
-- balances and logs are not considered. Tables that do not exist in a version are skipped.
select coalesce(max((xpath('/row/t/text()', query_to_xml(
         format('select coalesce(extract(epoch from max(updated_at))::bigint, 0) as t from public.%I', table_name),
         false, true, '')))[1]::text::bigint), 0)
  from information_schema.columns
 where table_schema = 'public' and column_name = 'updated_at'
   and table_name in ('settings', 'groups', 'channels', 'channel_model_pricing', 'channel_pricing_intervals',
                      'accounts', 'proxies', 'subscription_plans', 'promo_codes', 'error_passthrough_rules',
                      'user_group_rate_multipliers', 'scoped_admin_api_keys', 'payment_provider_instances');
