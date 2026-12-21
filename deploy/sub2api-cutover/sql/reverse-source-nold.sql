-- REVERSE-SOURCE-CONTRACT.md §1: N-old (new-api) side of the reverse catch-up and
-- of the N3 verifier interface. Isolated drill only; in production the owner
-- approves the schema, the roles and the PUBLIC changes first (README §9-18).
-- Run as N-old's database owner, then sql/cutover-n3-interface.sql.
--   cutover_ro.n_*          N-old's per-customer state (staging, owner only)
--   cutover_ro.n3_*_src     staging for the shared N3 views (interface file)
--   cutover_reverse_ro      the verifier's role: created and granted by the
--                           interface file (the four N3 views, nothing else)
--   cutover_reverse_writer  the catch-up's write role. Column-level only (QA 5.2):
--     users  SELECT id, username, quota, aff_quota, used_quota, status, deleted_at
--            UPDATE quota, used_quota, status, email, password, deleted_at
--            INSERT username, password, display_name, status, email, quota,
--                   used_quota, created_at, aff_code   (role and group take the
--                   column defaults: a new customer is a common user in 'default')
--     tokens SELECT id, user_id, key, name, remain_quota
--            UPDATE status, expired_time, remain_quota, unlimited_quota, group, allow_ips
--            INSERT user_id, key, status, name, created_time, accessed_time,
--                   expired_time, remain_quota, unlimited_quota, group, allow_ips
--     logs   SELECT request_id;  INSERT the consume-log columns; no UPDATE
--     sequences of the three tables: USAGE (nextval) only
--     database: CONNECT; TEMPORARY explicitly, because the drill stand-in stages
--     T's rows in temp tables inside its one transaction (drop it if gateway's
--     tool does not need it)
--   Never: role, group, aff_quota, access tokens, model limits, DELETE, TRUNCATE,
--   any other table (top_ups, options, channels, subscriptions), setval.
create schema if not exists cutover_ro;

create or replace view cutover_ro.n_users as
select u.id as n_user_id,
       case when u.username like 't2a-%' then 't:' || substr(u.username, 5) else 'n:' || u.id end as user_ref,
       u.role, u.email, u.username, (u.status = 1) as enabled, (u.deleted_at is not null) as deleted,
       u.quota + u.aff_quota as balance_units, u.quota, u.aff_quota, u.used_quota, u."group" as user_group
  from users u;

create or replace view cutover_ro.n_tokens as
select t.id as n_token_id, t.user_id as n_user_id, t.key as key_value,
       (t.status = 1 and t.deleted_at is null) as enabled, (t.deleted_at is not null) as deleted, t.status,
       t.expired_time as expires_epoch,
       case when t.unlimited_quota then 'unlimited' else 'limited' end as quota_mode,
       case when t.unlimited_quota then null else t.remain_quota end as remain_units,
       coalesce(nullif(t."group", ''), u."group") as group_name, t."group" as token_group,
       coalesce((select string_agg(x, ',' order by x) from regexp_split_to_table(replace(replace(coalesce(t.allow_ips, ''), ' ', ''), ',', ''), E'\n') x where x <> ''), '') as ip_allow,
       t.model_limits_enabled, coalesce(t.model_limits, '') as model_limits
  from tokens t join users u on u.id = t.user_id;

create or replace view cutover_ro.n_reverse_logs as
select l.request_id, l.user_id as n_user_id, l.token_id as n_token_id, l.quota as cost_units, l.created_at as created_epoch
  from logs l where l.type = 2 and l.request_id like 'reverse:%';

-- Staging for the shared N3 views (sql/cutover-n3-interface.sql, fluxgate-n3/1).
-- N-old is the target. Unlimited is the largest bigint, so N-old holding more
-- than T shows as "permission_expanded" in the verifier.
create or replace view cutover_ro.n3_keys_src as
select u.user_ref as account_id, md5(k.key_value) as key_ref,
       (case when k.quota_mode = 'unlimited' then 9223372036854775807 else k.remain_units end)::bigint as quota,
       coalesce(k.group_name, '') as groups, not k.enabled as revoked, k.expires_epoch::text as expires_at
  from cutover_ro.n_tokens k join cutover_ro.n_users u on u.n_user_id = k.n_user_id
 where not u.deleted;
create or replace view cutover_ro.n3_users_src as
select u.user_ref as account_id from cutover_ro.n_users u where not u.deleted;
drop view if exists cutover_ro.cutover_n3_keys, cutover_ro.cutover_n3_users, cutover_ro.cutover_writer_handoff;  -- interface file

do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'cutover_reverse_ro') then
    create role cutover_reverse_ro login nosuperuser nocreatedb nocreaterole noinherit;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'cutover_reverse_writer') then
    create role cutover_reverse_writer login nosuperuser nocreatedb nocreaterole noinherit;
  end if;
end $$;
-- start from nothing (earlier versions granted table-wide rights)
revoke all on all tables in schema cutover_ro from cutover_reverse_ro, cutover_reverse_writer;
revoke all on schema cutover_ro from cutover_reverse_writer;
revoke all on all tables in schema public from cutover_reverse_ro, cutover_reverse_writer;
revoke all on all sequences in schema public from cutover_reverse_writer;
grant usage on schema public to cutover_reverse_writer;
grant select (id, username, quota, aff_quota, used_quota, status, deleted_at) on users to cutover_reverse_writer;
grant update (quota, used_quota, status, email, password, deleted_at) on users to cutover_reverse_writer;
grant insert (username, password, display_name, status, email, quota, used_quota, created_at, aff_code) on users to cutover_reverse_writer;
grant select (id, user_id, key, name, remain_quota) on tokens to cutover_reverse_writer;
grant update (status, expired_time, remain_quota, unlimited_quota, "group", allow_ips) on tokens to cutover_reverse_writer;
grant insert (user_id, key, status, name, created_time, accessed_time, expired_time, remain_quota, unlimited_quota, "group", allow_ips)
  on tokens to cutover_reverse_writer;
grant select (request_id) on logs to cutover_reverse_writer;
grant insert (user_id, created_at, type, content, username, token_name, model_name, quota, prompt_tokens, completion_tokens,
              use_time, is_stream, channel_id, token_id, "group", request_id, other) on logs to cutover_reverse_writer;
grant usage on sequence users_id_seq, tokens_id_seq, logs_id_seq to cutover_reverse_writer;

-- PUBLIC (see reverse-source-t.sql for the reasoning): record, then neutralise.
select 'public_acl_before|database|' || coalesce(datacl::text, 'NULL (built-in default: PUBLIC CONNECT, TEMPORARY)') from pg_database where datname = current_database();
select 'public_acl_before|schema public|' || coalesce(nspacl::text, 'NULL') from pg_namespace where nspname = 'public';
select 'public_acl_before|functions in public executable by PUBLIC|' || count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and (p.proacl is null or exists (select 1 from aclexplode(p.proacl) a where a.grantee = 0 and a.privilege_type = 'EXECUTE'));
select 'other_login_roles|' || coalesce(string_agg(rolname, ',' order by rolname), '-') from pg_roles
 where rolcanlogin and not rolsuper and rolname not like 'cutover\_%' and rolname <> current_user;
do $$ begin
  execute format('revoke connect, temporary, create on database %I from public', current_database());
  execute format('grant connect on database %I to cutover_reverse_ro, cutover_reverse_writer', current_database());
  execute format('grant temporary on database %I to cutover_reverse_writer', current_database());
end $$;
revoke create, usage on schema public from public;
revoke execute on all functions in schema public from public;
select 'public_acl_after|database|' || coalesce(datacl::text, 'NULL') from pg_database where datname = current_database();
select 'public_acl_after|schema public|' || coalesce(nspacl::text, 'NULL') from pg_namespace where nspname = 'public';
