-- REVERSE-SOURCE-CONTRACT.md §1: N-old (new-api) side of the reverse catch-up.
-- Isolated drill only; in production the owner approves both roles first
-- (README §9). Run as N-old's database owner.
--   cutover_ro views    N-old's current per-customer state, read by the tool to
--                       compute and verify its writes
--   cutover_reverse_ro  SELECT on the views only (also used by the importer as its
--                       N-old source role, L11)
--   cutover_reverse_writer  the tool's write role: SELECT/INSERT/UPDATE on users,
--                       tokens and logs only, their sequences; no DELETE, no other
--                       table (top_ups, options, channels, subscriptions stay
--                       untouchable)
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

do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'cutover_reverse_ro') then
    create role cutover_reverse_ro login nosuperuser nocreatedb nocreaterole noinherit;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'cutover_reverse_writer') then
    create role cutover_reverse_writer login nosuperuser nocreatedb nocreaterole noinherit;
  end if;
end $$;
alter role cutover_reverse_ro set default_transaction_read_only = on;
revoke all on schema public from cutover_reverse_ro;
revoke all on all tables in schema public from cutover_reverse_ro;
grant usage on schema cutover_ro to cutover_reverse_ro, cutover_reverse_writer;
grant select on all tables in schema cutover_ro to cutover_reverse_ro, cutover_reverse_writer;
grant usage on schema public to cutover_reverse_writer;
grant select, insert, update on users, tokens, logs to cutover_reverse_writer;
grant usage, select on sequence users_id_seq, tokens_id_seq, logs_id_seq to cutover_reverse_writer;
