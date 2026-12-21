-- REVERSE-SOURCE-CONTRACT.md §1: read-only source views for the reverse catch-up
-- tool on T (new sub2api). Isolated drill only; in production the owner approves
-- the schema and the role first (README §9). Run as T's database owner.
-- The views expose only what the tool needs: no e-mail in clear except the e-mail
-- column the tool must carry back, no key material except the canonical key value
-- it must write to N-old, no password hash unless the customer changed it on T.
-- Stable references (contract §2):
--   user  'n:<N-old users.id>' for imported customers (importer receipt, or the
--         drill stand-in's users.notes 'new-api:<id>'); 't:<T users.id>' for
--         customers registered on T
--   key   canonical value = T key without a leading 'sk-' (custom keys verbatim)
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
       coalesce((select r.source_id from cutover_import_receipts r where r.entity_type = 'user' and r.target_id = u.id order by r.source_id limit 1),
                substring(u.notes from '^new-api:([0-9]+)$')::bigint) as n_user_id,
       case when coalesce((select r.source_id from cutover_import_receipts r where r.entity_type = 'user' and r.target_id = u.id limit 1),
                          substring(u.notes from '^new-api:([0-9]+)$')::bigint) is not null
            then 'n:' || coalesce((select r.source_id from cutover_import_receipts r where r.entity_type = 'user' and r.target_id = u.id order by r.source_id limit 1),
                                  substring(u.notes from '^new-api:([0-9]+)$')::bigint)
            else 't:' || u.id end as user_ref,
       u.role, u.email, u.username,
       (u.status = 'active') as enabled,
       (u.deleted_at is not null) as deleted,
       round(u.balance * 500000)::bigint as balance_units,
       case when u.password_hash like '!imported%' or u.password_hash = 'cutover-login-disabled' then null else u.password_hash end as password_hash_if_changed,
       u.concurrency, u.rpm_limit
  from users u;

create or replace view cutover_ro.t_keys as
select k.id as t_key_id, k.user_id as t_user_id,
       coalesce((select r.source_id from cutover_import_receipts r where r.entity_type in ('key', 'token') and r.target_id = k.id order by r.source_id limit 1),
                substring(k.name from '^new-api:([0-9]+) ')::bigint) as n_token_id,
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

-- Read-only role for the tool: the cutover_ro views only, nothing in public.
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'cutover_reverse_ro') then
    create role cutover_reverse_ro login nosuperuser nocreatedb nocreaterole noinherit;
  end if;
end $$;
alter role cutover_reverse_ro set default_transaction_read_only = on;
revoke all on schema public from cutover_reverse_ro;
revoke all on all tables in schema public from cutover_reverse_ro;
grant usage on schema cutover_ro to cutover_reverse_ro;
grant select on all tables in schema cutover_ro to cutover_reverse_ro;
