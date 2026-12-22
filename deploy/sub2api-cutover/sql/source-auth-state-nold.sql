-- cutover_source_auth_state on N-old (new-api), the source of the forward import,
-- version fluxgate-authstate/1. Gateway's import (PR 35) reads
--   SELECT password_eligible, totp_enabled, oauth_only
--     FROM cutover_source_auth_state WHERE source_instance = $1 AND user_id = $2
-- Columns, types and null contract confirmed by gateway's author against 4712c84.
-- Release and gateway pin this file by commit and sha256. Any change to a column,
-- type, grant or meaning needs a new version string and a new pin on both sides.
-- The version is readable as the comment on the view and from
--   cutover_source_auth_interface (version text, source_instance text).
--
-- Contract:
--   * Exactly one row per users.id (soft-deleted users included and marked).
--     Every column comes from users (primary key) or from a per-user aggregate,
--     so a duplicate cannot appear; the drill test checks it anyway.
--   * A boolean is NULL when it cannot be determined. It is never false in that
--     case, and the import must block on NULL, on a missing row, on a duplicate,
--     on a missing column and on a source_instance it does not expect.
--   * Non-secret state only: no password hash, no TOTP secret, no backup codes, no
--     passkey public key or credential id, no provider subject or e-mail.
--
-- Columns:
--   source_instance        text    'fluxgate-newapi-n-old'
--   user_id                bigint  users.id
--   account_enabled        boolean users.status = 1; NULL if status is NULL
--   soft_deleted           boolean users.deleted_at is not null
--   has_password           boolean users.password <> '' (new-api stores '' for
--                                  accounts without a password); NULL if the
--                                  password is NULL (V4: the column is NOT NULL
--                                  in new-api, this is a guard)
--   password_login_switch  boolean effective option PasswordLoginEnabled: the
--                                  options row 'true'/'false', the code default
--                                  true when the row is absent, NULL otherwise
--   password_eligible      boolean account_enabled and not soft_deleted and
--                                  has_password and password_login_switch
--                                  (three-valued: NULL if any input is NULL and
--                                  the rest do not already make it false)
--   totp_enabled           boolean a two_fas row that is enabled and not deleted;
--                                  NULL if that row's is_enabled is NULL (V3)
--   totp_locked            boolean enabled and locked_until in the future;
--                                  NULL when totp_enabled is NULL
--   passkey_enrolled       boolean a passkey_credentials row that is not deleted
--   oauth_bindings         bigint  bound providers: the built-in id columns
--                                  (github, discord, oidc, wechat, telegram,
--                                  linux_do), user_oauth_bindings rows and
--                                  external_identity_claims rows
--   oauth_state_known      boolean every bound provider's switch is readable
--   oauth_only             boolean in this order (security V1, V4):
--                                  false when the account is soft-deleted or
--                                  disabled; NULL when account_enabled is NULL;
--                                  NULL when the password is NULL; false when
--                                  has_password; NULL when oauth_state_known is
--                                  false; otherwise oauth_bindings > 0
--   oauth_login_available  boolean false when the account is soft-deleted or
--                                  disabled; NULL when account_enabled is NULL;
--                                  NULL when oauth_state_known is false;
--                                  otherwise at least one bound provider is on
-- Provider switches read (options key, code default when the row is absent):
--   GitHubOAuthEnabled false, discord.enabled false, oidc.enabled false,
--   WeChatAuthEnabled false, TelegramOAuthEnabled false, LinuxDOOAuthEnabled false;
--   custom providers: custom_oauth_providers.enabled (NULL = unknown).
--   external_identity_claims has no switch release can map, so a claim makes the
--   state unknown.
-- Grants: SELECT on the two views only, to cutover_import_ro (drill). The view runs with
-- its owner's rights, so a stricter import role needs nothing on the base tables.
-- Run as N-old's database owner.

create or replace view public.cutover_source_auth_state as
with opt as (
  select k.key,
         case when o.key is null then k.dflt
              when o.value = 'true' then true
              when o.value = 'false' then false
              else null end as on_
    from (values ('PasswordLoginEnabled', true), ('GitHubOAuthEnabled', false), ('discord.enabled', false),
                 ('oidc.enabled', false), ('WeChatAuthEnabled', false), ('TelegramOAuthEnabled', false),
                 ('LinuxDOOAuthEnabled', false)) as k(key, dflt)
    left join options o on o.key = k.key
),
sw as (
  select max(on_::int) filter (where key = 'PasswordLoginEnabled')  as pw,
         count(*) filter (where key = 'PasswordLoginEnabled' and on_ is null) as pw_unknown,
         bool_or(on_) filter (where key = 'GitHubOAuthEnabled')   as github,
         bool_or(on_) filter (where key = 'discord.enabled')      as discord,
         bool_or(on_) filter (where key = 'oidc.enabled')         as oidc,
         bool_or(on_) filter (where key = 'WeChatAuthEnabled')    as wechat,
         bool_or(on_) filter (where key = 'TelegramOAuthEnabled') as telegram,
         bool_or(on_) filter (where key = 'LinuxDOOAuthEnabled')  as linux_do
    from opt
),
-- one row per (user, bound provider) with that provider's switch (NULL = unknown)
bound as (
  select u.id as user_id, b.on_
    from users u, sw
   cross join lateral (values
      (coalesce(u.github_id, '')   <> '', sw.github),
      (coalesce(u.discord_id, '')  <> '', sw.discord),
      (coalesce(u.oidc_id, '')     <> '', sw.oidc),
      (coalesce(u.wechat_id, '')   <> '', sw.wechat),
      (coalesce(u.telegram_id, '') <> '', sw.telegram),
      (coalesce(u.linux_do_id, '') <> '', sw.linux_do)) as b(is_bound, on_)
   where b.is_bound
  union all
  select ub.user_id, p.enabled
    from user_oauth_bindings ub left join custom_oauth_providers p on p.id = ub.provider_id
  union all
  select c.user_id, null::boolean from external_identity_claims c
),
b as (
  select user_id, count(*) as n, bool_and(on_ is not null) as known, bool_or(on_) as any_on
    from bound group by user_id
),
-- two_fas.user_id is unique: at most one row per user. A live row whose is_enabled
-- is NULL leaves TOTP undetermined (V3).
tf as (
  select user_id,
         case when bool_or(is_enabled and deleted_at is null) then true
              when bool_or(is_enabled is null and deleted_at is null) then null
              else false end as enabled,
         case when bool_or(is_enabled and deleted_at is null and locked_until > now()) then true
              when bool_or(is_enabled is null and deleted_at is null) then null
              else false end as locked
    from two_fas group by user_id
),
pk as (
  select user_id, true as enrolled from passkey_credentials where deleted_at is null group by user_id
)
select 'fluxgate-newapi-n-old'::text as source_instance,
       u.id::bigint as user_id,
       case when u.status is null then null else u.status = 1 end::boolean as account_enabled,
       (u.deleted_at is not null)::boolean as soft_deleted,
       (u.password <> '')::boolean as has_password,
       (case when sw.pw_unknown > 0 then null else sw.pw = 1 end)::boolean as password_login_switch,
       ((case when u.status is null then null else u.status = 1 end)
        and u.deleted_at is null
        and u.password <> ''
        and (case when sw.pw_unknown > 0 then null else sw.pw = 1 end))::boolean as password_eligible,
       (case when tf.user_id is null then false else tf.enabled end)::boolean as totp_enabled,
       (case when tf.user_id is null then false else tf.locked end)::boolean as totp_locked,
       coalesce(pk.enrolled, false)::boolean as passkey_enrolled,
       coalesce(b.n, 0)::bigint as oauth_bindings,
       coalesce(b.known, true)::boolean as oauth_state_known,
       -- V1: a soft-deleted or disabled account is never usable through OAuth either
       (case when u.deleted_at is not null or u.status <> 1 then false
             when u.status is null then null
             when u.password is null then null
             when u.password <> '' then false
             when not coalesce(b.known, true) then null
             else coalesce(b.n, 0) > 0 end)::boolean as oauth_only,
       (case when u.deleted_at is not null or u.status <> 1 then false
             when u.status is null then null
             when not coalesce(b.known, true) then null
             else coalesce(b.any_on, false) end)::boolean as oauth_login_available
  from users u
 cross join sw
  left join b  on b.user_id  = u.id
  left join tf on tf.user_id = u.id
  left join pk on pk.user_id = u.id;

comment on view public.cutover_source_auth_state is 'fluxgate-authstate/1';

create or replace view public.cutover_source_auth_interface as
select 'fluxgate-authstate/1'::text as version, 'fluxgate-newapi-n-old'::text as source_instance;
comment on view public.cutover_source_auth_interface is 'fluxgate-authstate/1';

revoke all on public.cutover_source_auth_state, public.cutover_source_auth_interface from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'cutover_import_ro') then
    execute 'grant select on public.cutover_source_auth_state, public.cutover_source_auth_interface to cutover_import_ro';
  end if;
end $$;
