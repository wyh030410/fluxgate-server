-- REVERSE-SOURCE-CONTRACT.md §1: T (new sub2api) side of the reverse catch-up and
-- of the N3 verifier interface. Isolated drill only; in production the owner
-- approves the schema, the roles and the PUBLIC changes first (README §9-18).
-- Run as T's database owner, then sql/cutover-n3-interface.sql.
--   cutover_ro.t_*        T's per-customer state for the catch-up tool
--   cutover_catchup_ro    SELECT on the t_* views only (the catch-up's T reader)
--   cutover_ro.n3_*_src   staging for the shared N3 views (interface file)
--   cutover_reverse_ro    the verifier's role: created and granted by the
--                         interface file (the four N3 views, nothing else)
-- The views expose only what the tool needs: no e-mail in clear except the e-mail
-- column the tool must carry back, no key material except the canonical key value
-- it must write to N-old, no password hash unless the customer changed it on T.
-- Stable references (contract §2):
--   user  'n:<N-old users.id>' for imported customers, from the importer's receipt
--         only (QA H2: never users.notes or a username); 't:<T users.id>' for
--         customers registered on T. receipt_count > 1 is a conflict: rollback.sh
--         refuses the whole batch before the tool runs (exit 3).
--   key   canonical value = T key without a leading 'sk-' (custom keys verbatim);
--         an imported key's N-old token id comes from its receipt, entity_type 'key'
--         only (QA L4, agreed with gateway): source_id = N-old tokens.id,
--         target_id = T api_keys.id
-- Receipt source_instance (QA L4, pending gateway's answer): every receipt read uses
--   coalesce(nullif(current_setting('cutover.receipt_source_instance', true), ''), 'new-api')
-- so the value can be changed without editing SQL: ALTER DATABASE <T db> SET
-- cutover.receipt_source_instance = '<value>' (new sessions, the verifier's included).
-- The importer's receipts table (gateway tools/sub2api-cutover/sql/
-- 253_cutover_import_receipts.sql) is created empty if the importer did not
-- create it, so the views also compile on a T imported by the drill stand-in.
create table if not exists cutover_import_receipts (
  source_instance text not null, entity_type text not null, source_id bigint not null, target_id bigint not null,
  fingerprint text not null, created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  primary key (source_instance, entity_type, source_id));
create schema if not exists cutover_ro;

create or replace view cutover_ro.t_users as
select u.id as t_user_id,
       r.n_user_id, r.receipt_count,
       case when r.n_user_id is not null then 'n:' || r.n_user_id else 't:' || u.id end as user_ref,
       u.role, u.email, u.username,
       (u.status = 'active') as enabled,
       (u.deleted_at is not null) as deleted,
       round(u.balance * 500000)::bigint as balance_units,
       case when u.password_hash like '!imported%' or u.password_hash = 'cutover-login-disabled' then null else u.password_hash end as password_hash_if_changed,
       u.concurrency, u.rpm_limit,
       coalesce(round((select sum(l.actual_cost) from usage_logs l where l.user_id = u.id and l.request_id not like 's2a-old:%') * 500000)::bigint, 0)
         as native_usage_units
  from users u
  left join lateral (select min(c.source_id) as n_user_id, count(*) as receipt_count from cutover_import_receipts c
                      where c.source_instance = coalesce(nullif(current_setting('cutover.receipt_source_instance', true), ''), 'new-api') and c.entity_type = 'user' and c.target_id = u.id) r on true;

create or replace view cutover_ro.t_keys as
select k.id as t_key_id, k.user_id as t_user_id,
       (select min(c.source_id) from cutover_import_receipts c
         where c.source_instance = coalesce(nullif(current_setting('cutover.receipt_source_instance', true), ''), 'new-api') and c.entity_type = 'key' and c.target_id = k.id) as n_token_id,
       case when k.key like 'sk-%' then substr(k.key, 4) else k.key end as key_value,
       case when k.key like 'sk-%' then 'sk' else 'custom' end as key_format,
       (k.status = 'active' and k.deleted_at is null) as enabled,
       (k.deleted_at is not null) as deleted,
       coalesce(extract(epoch from k.expires_at)::bigint, -1) as expires_epoch,
       case when coalesce(k.quota, 0) = 0 then 'unlimited' else 'limited' end as quota_mode,
       case when coalesce(k.quota, 0) = 0 then null else greatest(round((k.quota - coalesce(k.quota_used, 0)) * 500000)::bigint, 0) end as remain_units,
       g.name as group_name,
       coalesce((select string_agg(x, ',' order by x) from jsonb_array_elements_text(coalesce(k.ip_whitelist::jsonb, '[]'::jsonb)) x), '') as ip_allow,
       coalesce((select string_agg(x, ',' order by x) from jsonb_array_elements_text(coalesce(k.ip_blacklist::jsonb, '[]'::jsonb)) x), '') as ip_block,
       coalesce(k.rate_limit_5h, 0) as rate_limit_5h, coalesce(k.rate_limit_1d, 0) as rate_limit_1d, coalesce(k.rate_limit_7d, 0) as rate_limit_7d
  from api_keys k left join groups g on g.id = k.group_id;

-- T's own charges since opening (imported S-old history 's2a-old:%' excluded).
create or replace view cutover_ro.t_usage as
select l.request_id, l.user_id as t_user_id, l.api_key_id as t_key_id, l.model, l.input_tokens, l.output_tokens,
       round(l.actual_cost * 500000)::bigint as cost_units, l.stream, extract(epoch from l.created_at)::bigint as created_epoch
  from usage_logs l where l.request_id not like 's2a-old:%';

create or replace view cutover_ro.t_user_subscriptions as
select s.user_id as t_user_id, g.name as group_name, s.status,
       extract(epoch from s.starts_at)::bigint as starts_epoch, coalesce(extract(epoch from s.expires_at)::bigint, -1) as expires_epoch,
       (s.deleted_at is not null) as deleted
  from user_subscriptions s left join groups g on g.id = s.group_id;

create or replace view cutover_ro.t_user_allowed_groups as
select a.user_id as t_user_id, g.name as group_name from user_allowed_groups a join groups g on g.id = a.group_id;

create or replace view cutover_ro.t_user_platform_quotas as
select q.user_id as t_user_id, q.platform, q.daily_limit_usd, q.weekly_limit_usd, q.monthly_limit_usd
  from user_platform_quotas q;

-- Staging for the shared N3 views (sql/cutover-n3-interface.sql, fluxgate-n3/1).
-- T is the source of the comparison. Every key of a customer is listed; deleted or
-- disabled keys are revoked, so a key revoked on T must be revoked on N-old too.
create or replace view cutover_ro.n3_keys_src as
select u.user_ref as account_id, md5(k.key_value) as key_ref,
       (case when k.quota_mode = 'unlimited' then 9223372036854775807 else k.remain_units end)::bigint as quota,
       coalesce(k.group_name, '') as groups, not k.enabled as revoked, k.expires_epoch::text as expires_at
  from cutover_ro.t_keys k join cutover_ro.t_users u on u.t_user_id = k.t_user_id
 where u.role = 'user' and not u.deleted;
create or replace view cutover_ro.n3_users_src as
select u.user_ref as account_id from cutover_ro.t_users u where u.role = 'user' and not u.deleted;
drop view if exists cutover_ro.cutover_n3_keys, cutover_ro.cutover_n3_users;  -- recreated by the interface file

-- Roles. noinherit, read-only by default, search_path cutover_ro only.
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'cutover_catchup_ro') then
    create role cutover_catchup_ro login nosuperuser nocreatedb nocreaterole noinherit;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'cutover_reverse_ro') then
    create role cutover_reverse_ro login nosuperuser nocreatedb nocreaterole noinherit;
  end if;
end $$;
alter role cutover_catchup_ro set default_transaction_read_only = on;
alter role cutover_catchup_ro set search_path = cutover_ro;
revoke all on all tables in schema cutover_ro from cutover_catchup_ro, cutover_reverse_ro;
revoke all on all tables in schema public from cutover_catchup_ro, cutover_reverse_ro;
grant usage on schema cutover_ro to cutover_catchup_ro;
grant select on cutover_ro.t_users, cutover_ro.t_keys, cutover_ro.t_usage, cutover_ro.t_user_subscriptions,
                cutover_ro.t_user_allowed_groups, cutover_ro.t_user_platform_quotas to cutover_catchup_ro;

do $$ begin
  execute format('grant connect on database %I to cutover_catchup_ro, cutover_reverse_ro', current_database());
end $$;
-- PUBLIC (QA M3, PR #45): CONNECT on the database, USAGE on schema public and
-- EXECUTE on functions are left as they are. Only TEMPORARY and CREATE on the
-- database and CREATE on schema public are revoked from PUBLIC, and only after every
-- existing role that has them today got them explicitly: every non-superuser role,
-- login roles and NOLOGIN group roles alike (a group is what SET ROLE reaches), other
-- than pg_* and the five cutover roles release manages by name (QA N5: other cutover_*
-- roles, e.g. gateway's, are included). The block then compares each such role's
-- effective CONNECT, TEMPORARY, CREATE, schema USAGE and schema CREATE (inherited
-- membership included) before and after, and raises if any lost one. The apply
-- output (public_acl_*, other_login_roles, other_group_roles) is the snapshot; the
-- caller writes it to a temporary file and renames it (atomic, README §9-18).
-- M3b (security d857e52):
--   - The raise undoes the PUBLIC block only. This file is not one transaction:
--     what ran before the block (schema, roles, grants, views)
--     stays applied; fix the cause and re-run the file (it is re-runnable).
select 'public_acl_before|database|' || coalesce(datacl::text, 'NULL (built-in default: PUBLIC CONNECT, TEMPORARY)') from pg_database where datname = current_database();
select 'public_acl_before|schema public|' || coalesce(nspacl::text, 'NULL') from pg_namespace where nspname = 'public';
select 'other_login_roles|' || coalesce(string_agg(rolname, ',' order by rolname), '-') from pg_roles
 where rolcanlogin and not rolsuper and rolname !~ '^pg_' and rolname not in ('cutover_reverse_ro', 'cutover_reverse_writer', 'cutover_reverse_definer', 'cutover_catchup_ro', 'cutover_import_ro') and rolname <> current_user;
select 'other_group_roles|' || coalesce(string_agg(rolname, ',' order by rolname), '-') from pg_roles
 where not rolcanlogin and not rolsuper and rolname !~ '^pg_' and rolname not in ('cutover_reverse_ro', 'cutover_reverse_writer', 'cutover_reverse_definer', 'cutover_catchup_ro', 'cutover_import_ro');
do $$
declare r record; db text := current_database(); before text; after text; lost text := '';
begin
  select string_agg(rolname || ':' || has_database_privilege(oid, db, 'CONNECT') || has_database_privilege(oid, db, 'TEMPORARY')
                    || has_database_privilege(oid, db, 'CREATE') || has_schema_privilege(oid, 'public', 'USAGE')
                    || has_schema_privilege(oid, 'public', 'CREATE'), ',' order by rolname) into before
    from pg_roles where not rolsuper and rolname !~ '^pg_' and rolname not in ('cutover_reverse_ro', 'cutover_reverse_writer', 'cutover_reverse_definer', 'cutover_catchup_ro', 'cutover_import_ro');
  for r in select oid, rolname from pg_roles where not rolsuper and rolname !~ '^pg_' and rolname not in ('cutover_reverse_ro', 'cutover_reverse_writer', 'cutover_reverse_definer', 'cutover_catchup_ro', 'cutover_import_ro') loop
    if has_database_privilege(r.oid, db, 'TEMPORARY') then execute format('grant temporary on database %I to %I', db, r.rolname); end if;
    if has_database_privilege(r.oid, db, 'CREATE') then execute format('grant create on database %I to %I', db, r.rolname); end if;
    if has_schema_privilege(r.oid, 'public', 'CREATE') then execute format('grant create on schema public to %I', r.rolname); end if;
  end loop;
  execute format('revoke temporary, create on database %I from public', db);
  revoke create on schema public from public;
  select string_agg(rolname || ':' || has_database_privilege(oid, db, 'CONNECT') || has_database_privilege(oid, db, 'TEMPORARY')
                    || has_database_privilege(oid, db, 'CREATE') || has_schema_privilege(oid, 'public', 'USAGE')
                    || has_schema_privilege(oid, 'public', 'CREATE'), ',' order by rolname) into after
    from pg_roles where not rolsuper and rolname !~ '^pg_' and rolname not in ('cutover_reverse_ro', 'cutover_reverse_writer', 'cutover_reverse_definer', 'cutover_catchup_ro', 'cutover_import_ro');
  if coalesce(before, '') <> coalesce(after, '') then
    raise exception 'M3: the PUBLIC lockdown would change the access of existing login roles (before %, after %); nothing changed', before, after;
  end if;
  raise notice 'M3: existing login roles keep CONNECT, TEMPORARY, CREATE and schema access: %', coalesce(after, '-');
end $$;
select 'public_acl_after|database|' || coalesce(datacl::text, 'NULL') from pg_database where datname = current_database();
select 'public_acl_after|schema public|' || coalesce(nspacl::text, 'NULL') from pg_namespace where nspname = 'public';
