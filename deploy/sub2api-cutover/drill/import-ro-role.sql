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
grant select on all tables in schema public to cutover_import_ro;
do $$ begin
  if to_regclass('public.users_pw_backup') is not null then
    execute 'revoke all on public.users_pw_backup from cutover_import_ro';
  end if;
end $$;
-- After sql/reverse-source-nold.sql, PUBLIC no longer has CONNECT on N-old.
do $$ begin
  execute format('grant connect on database %I to cutover_import_ro', current_database());
end $$;
