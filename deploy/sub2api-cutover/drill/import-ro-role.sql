-- DRILL ONLY (security L11/N5): a SELECT-only role for the importer's source
-- connections. In production the owner approves such a role first (README §9).
-- Run as the source database owner (N-old and S-old).
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'cutover_import_ro') then
    create role cutover_import_ro login nosuperuser nocreatedb nocreaterole noinherit;
  end if;
end $$;
alter role cutover_import_ro set default_transaction_read_only = on;
grant usage on schema public to cutover_import_ro;
-- QA M2 (PR #45): an allow-list of what the importer reads, nothing else:
--   N-old  users (listed columns), tokens (listed; the key value is carried to T, so
--          it is readable), cutover_source_auth_state and cutover_source_auth_interface
--   S-old  users (listed columns), usage_logs (listed columns)
-- A strictly view-only role needs import views from gateway (owner decision).
revoke all on all tables in schema public from cutover_import_ro;
do $$ declare t text; begin
  foreach t in array array['cutover_source_auth_state', 'cutover_source_auth_interface'] loop
    if to_regclass('public.' || t) is not null then execute format('grant select on public.%I to cutover_import_ro', t); end if;
  end loop;
end $$;
-- No credential material (security, PR #45 auth-state review; M2b, security d857e52):
-- tables of second factors and the password backup are closed entirely; users,
-- tokens and usage_logs are readable only in the columns listed below (an explicit
-- allow-list, not a deny pattern: N-old users.setting holds webhook_secret,
-- gotify_token and bark_url; github_id, oidc_id, wechat_id, telegram_id,
-- stripe_customer, remark, aff_history and S-old ip_address, user_agent, session_id
-- are left out as well). A listed column that does not exist on this side is
-- skipped. As a second guard the block stops if a listed column looks like a secret.
-- Login eligibility is read through cutover_source_auth_state (N-old) only. Gateway's
-- importer needs exactly what its import reads; extending the list is an owner
-- decision (README §9).
do $$
declare t text; cols text;
  allow constant jsonb := jsonb_build_object(
    'users', jsonb_build_array('id', 'username', 'display_name', 'role', 'status', 'email', 'quota', 'used_quota', 'request_count',
                               'group', 'aff_code', 'aff_count', 'aff_quota', 'inviter_id', 'deleted_at', 'created_at', 'last_login_at',
                               'balance', 'concurrency', 'updated_at'),
    'tokens', jsonb_build_array('id', 'user_id', 'key', 'status', 'name', 'created_time', 'accessed_time', 'expired_time', 'remain_quota',
                                'unlimited_quota', 'model_limits_enabled', 'model_limits', 'allow_ips', 'used_quota', 'group', 'deleted_at'),
    'usage_logs', jsonb_build_array('id', 'user_id', 'api_key_id', 'account_id', 'group_id', 'subscription_id', 'request_id', 'model',
                                    'input_tokens', 'output_tokens', 'cache_creation_tokens', 'cache_read_tokens', 'cache_creation_5m_tokens',
                                    'cache_creation_1h_tokens', 'input_cost', 'output_cost', 'cache_creation_cost', 'cache_read_cost',
                                    'total_cost', 'actual_cost', 'stream', 'duration_ms', 'first_token_ms', 'created_at', 'rate_multiplier',
                                    'billing_type'));
  re constant text := '^(password|password_hash|access_token|refresh_token|id_token|token_hash|secret|setting|settings|code_hash|public_key|credential_id|credentials|.*_secret|.*_secret_.*|.*_token|totp_.*)$';
begin
  foreach t in array array['users_pw_backup', 'two_fas', 'two_fa_backup_codes', 'passkey_credentials'] loop
    if to_regclass('public.' || t) is not null then
      execute format('revoke all on public.%I from cutover_import_ro', t);
    end if;
  end loop;
  if exists (select 1 from jsonb_each(allow) a, jsonb_array_elements_text(a.value) c where c ~ re) then
    raise exception 'M2b: a column on the import allow-list looks like a secret';
  end if;
  for t in select key from jsonb_each(allow) loop
    continue when to_regclass('public.' || t) is null;
    execute format('revoke all on public.%I from cutover_import_ro', t);
    select string_agg(quote_ident(c.column_name), ', ' order by c.ordinal_position) into cols
      from information_schema.columns c
     where c.table_schema = 'public' and c.table_name = t
       and c.column_name in (select jsonb_array_elements_text(allow -> t));
    if cols is not null then
      execute format('grant select (%s) on public.%I to cutover_import_ro', cols, t);
    end if;
  end loop;
end $$;
-- QA N4: no TEMPORARY for the importer. A role cannot be denied what PUBLIC grants,
-- so where PUBLIC still has TEMPORARY (S-old; N-old after sql/reverse-source-nold.sql
-- no longer does) it is revoked from PUBLIC the M3 way: every other non-superuser
-- role that has it (login and group roles; not pg_* or release's cutover roles) gets
-- it explicitly first, the effective rights are compared before and after, and the
-- block raises if any role lost one. Then the importer must have none.
do $$
declare r record; db text := current_database(); before text; after text;
  managed constant text[] := array['cutover_reverse_ro', 'cutover_reverse_writer', 'cutover_reverse_definer', 'cutover_catchup_ro', 'cutover_import_ro'];
begin
  if has_database_privilege('public', db, 'TEMPORARY') then
    select string_agg(rolname || ':' || has_database_privilege(oid, db, 'TEMPORARY'), ',' order by rolname) into before
      from pg_roles where not rolsuper and rolname !~ '^pg_' and rolname <> all (managed);
    for r in select oid, rolname from pg_roles where not rolsuper and rolname !~ '^pg_' and rolname <> all (managed) loop
      if has_database_privilege(r.oid, db, 'TEMPORARY') then execute format('grant temporary on database %I to %I', db, r.rolname); end if;
    end loop;
    execute format('revoke temporary on database %I from public', db);
    select string_agg(rolname || ':' || has_database_privilege(oid, db, 'TEMPORARY'), ',' order by rolname) into after
      from pg_roles where not rolsuper and rolname !~ '^pg_' and rolname <> all (managed);
    if coalesce(before, '') <> coalesce(after, '') then
      raise exception 'N4: revoking TEMPORARY from PUBLIC would change other roles (before %, after %)', before, after;
    end if;
  end if;
  execute format('revoke temporary on database %I from cutover_import_ro', db);
  if has_database_privilege('cutover_import_ro', db, 'TEMPORARY') then
    raise exception 'N4: cutover_import_ro still has TEMPORARY (through a role it belongs to)';
  end if;
end $$;
-- After sql/reverse-source-nold.sql, PUBLIC no longer has CONNECT on N-old.
do $$ begin
  execute format('grant connect on database %I to cutover_import_ro', current_database());
end $$;
