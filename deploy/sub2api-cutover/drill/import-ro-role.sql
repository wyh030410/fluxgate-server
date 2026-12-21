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
--   N-old  users (no secret column), tokens (the key value is carried to T, so it
--          is readable), cutover_source_auth_state and cutover_source_auth_interface
--   S-old  users (no secret column), usage_logs
-- A strictly view-only role needs import views from gateway (owner decision).
revoke all on all tables in schema public from cutover_import_ro;
do $$ declare t text; begin
  foreach t in array array['users', 'tokens', 'usage_logs', 'cutover_source_auth_state', 'cutover_source_auth_interface'] loop
    if to_regclass('public.' || t) is not null then execute format('grant select on public.%I to cutover_import_ro', t); end if;
  end loop;
end $$;
-- No credential material (security, PR #45 auth-state review): tables of second
-- factors and the password backup are closed entirely; in every other table the
-- columns that hold a password, token, secret, key material or provider credentials
-- are left out of a column-level grant. Login eligibility is read through
-- cutover_source_auth_state (N-old, sql/source-auth-state-nold.sql) only.
do $$
declare t record; cols text;
  re constant text := '^(password|password_hash|access_token|refresh_token|id_token|token_hash|secret|code_hash|public_key|credential_id|credentials|.*_secret|.*_secret_.*|totp_.*)$';
begin
  foreach cols in array array['users_pw_backup', 'two_fas', 'two_fa_backup_codes', 'passkey_credentials'] loop
    if to_regclass('public.' || cols) is not null then
      execute format('revoke all on public.%I from cutover_import_ro', cols);
    end if;
  end loop;
  for t in select c.table_name from information_schema.columns c
             join information_schema.tables b on b.table_schema = c.table_schema and b.table_name = c.table_name
            where c.table_schema = 'public' and b.table_type = 'BASE TABLE' and c.column_name ~ re
              and c.table_name in ('users', 'tokens', 'usage_logs')
            group by c.table_name loop
    execute format('revoke select on public.%I from cutover_import_ro', t.table_name);
    select string_agg(quote_ident(column_name), ', ' order by ordinal_position) into cols
      from information_schema.columns where table_schema = 'public' and table_name = t.table_name and column_name !~ re;
    if cols is not null then
      execute format('grant select (%s) on public.%I to cutover_import_ro', cols, t.table_name);
    end if;
  end loop;
end $$;
-- After sql/reverse-source-nold.sql, PUBLIC no longer has CONNECT on N-old.
do $$ begin
  execute format('grant connect on database %I to cutover_import_ro', current_database());
end $$;
