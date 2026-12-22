-- REVERSE-SOURCE-CONTRACT.md §1: N-old (new-api) side of the reverse catch-up and
-- of the N3 verifier interface. Isolated drill only; in production the owner
-- approves the schema, the roles and the PUBLIC changes first (README §9-18).
-- Run as N-old's database owner, then sql/cutover-n3-interface.sql. The owner of the
-- database and of users, tokens and logs with CREATEROLE is enough; a superuser is
-- not needed (security info d857e52; README §9-18). PostgreSQL 15 (N-old's version).
--   cutover_ro.n_*          N-old's per-customer state (staging, owner only)
--   cutover_ro.n3_*_src     staging for the shared N3 views (interface file)
--   cutover_reverse_ro      the verifier's role: created and granted by the
--                           interface file (the four N3 views, nothing else)
--   cutover_reverse_writer  the catch-up's write role. Column grants (QA 5.2) AND
--     row-level security (QA H1, PR #45): it sees and changes only the rows of the
--     customers in the current handover's scope, never an admin or root.
--     users  SELECT id, username, quota, aff_quota, used_quota, status, deleted_at
--            UPDATE quota, used_quota, status, email, password, deleted_at
--            no INSERT: a customer registered on T is created only through
--            cutover_ro.register_t_user() (below)
--     tokens SELECT id, user_id, key, name, remain_quota
--            UPDATE status, expired_time, remain_quota, unlimited_quota, group, allow_ips
--            INSERT user_id, key, status, name, created_time, accessed_time,
--                   expired_time, remain_quota, unlimited_quota, group, allow_ips
--     logs   SELECT request_id;  INSERT the consume-log columns; no UPDATE
--     rows   users: id in cutover_ro.reverse_scope_ids(); tokens and logs: user_id
--            in it. The set is empty unless N-old's handover_state is new_frozen
--            (release's catch-up session alive, QA N1),
--            and holds only N-old users with role < 10 (never admin 10 or root
--            100; new-api's root is role 100, id 1 is not assumed) that release
--            mapped for that handover id (reverse_scope, by receipt) or that
--            register_t_user() created for a T user still in that scope
--            (reverse_registered); an empty scope (a refused mapping) gives nothing.
--     sequences of tokens and logs: USAGE (nextval) only
--     database: CONNECT; TEMPORARY explicitly, because the drill stand-in stages
--     T's rows in temp tables inside its one transaction (drop it if gateway's
--     tool does not need it)
--   cutover_reverse_definer  NOLOGIN. Owns reverse_scope_ids() and register_t_user()
--     (SECURITY DEFINER, fixed search_path). May read users(id, username, role),
--     insert a common user (role < 10 by policy) and write the ledger. Nobody can
--     log in as it; the writer only calls the two functions.
--   cutover_ro.reverse_scope       (handover_id, t_user_id, n_user_id): written by
--     rollback.sh as the owner right before the tool, from T's import receipts;
--     n_user_id null = registered on T. The writer can read it, never write it.
--   cutover_ro.reverse_registered  (handover_id, t_user_id, n_user_id): ledger of
--     the N-old users register_t_user() created. Mapping is by these ids only,
--     never by username (QA H2).
--   Never: role, group, aff_quota, access tokens, model limits, DELETE, TRUNCATE,
--   any other table (top_ups, options, channels, subscriptions), setval.
-- RLS is enabled (not forced) on users, tokens and logs. Every other role keeps
-- its access through the policy fluxgate_cutover_others (QA M3); the table owner
-- and superusers are not subject to RLS. In production this is an owner decision
-- (README §9-18).
create schema if not exists cutover_ro;
-- QA N1 / coco (PR #45 round 4): the writer's scope and the freeze proof exist only
-- while release's catch-up session is alive. Release (rollback.sh) holds the
-- advisory lock (8095, 1) on N-old in a session of a superuser or of cutover_ro's
-- owner for the catch-up and the verifier, and nothing else; the session ends with
-- the rollback.sh process (also on SIGKILL: its stdin closes within a second), and
-- with it the lock. The record of release's writer state is handover_state_rec;
-- handover_state is a view that shows new_frozen only while that session holds the
-- lock (new_frozen_inactive otherwise), so cutover_writer_handoff.frozen (interface
-- file, unchanged) and reverse_scope_ids() are true or non-empty only then. Anyone
-- can check it from the database alone (cutover.sh writer-check).
create table if not exists cutover_ro.handover_state_rec (
  source_instance text primary key, state text not null, handover_id text not null, at timestamptz not null default now());
do $$ begin
  -- earlier versions kept the record in a table named handover_state: move it
  if exists (select 1 from pg_class c where c.oid = to_regclass('cutover_ro.handover_state') and c.relkind = 'r') then
    insert into cutover_ro.handover_state_rec(source_instance, state, handover_id, at)
      select source_instance, state, handover_id, at from cutover_ro.handover_state on conflict (source_instance) do nothing;
    drop table cutover_ro.handover_state cascade;   -- its dependent views are recreated below and by the interface file
  end if;
end $$;
create or replace function cutover_ro.catchup_active() returns boolean
  language sql stable set search_path = pg_catalog, pg_temp as $f$
  select exists (
    select 1 from pg_locks l join pg_stat_activity a on a.pid = l.pid join pg_roles r on r.rolname = a.usename
     where l.locktype = 'advisory' and l.classid = 8095 and l.objid = 1 and l.objsubid = 2 and l.granted
       and l.database = (select d.oid from pg_database d where d.datname = current_database())
       and (r.rolsuper or r.oid = (select n.nspowner from pg_namespace n where n.nspname = 'cutover_ro')))
$f$;
create or replace view cutover_ro.handover_state as
select r.source_instance,
       case when r.state = 'new_frozen' and not cutover_ro.catchup_active() then 'new_frozen_inactive' else r.state end as state,
       r.handover_id, r.at
  from cutover_ro.handover_state_rec r;
create table if not exists cutover_ro.reverse_scope (
  handover_id text not null, t_user_id bigint not null, n_user_id bigint,
  primary key (handover_id, t_user_id));
create table if not exists cutover_ro.reverse_registered (
  handover_id text not null, t_user_id bigint not null, n_user_id bigint not null unique, at timestamptz not null default now(),
  primary key (handover_id, t_user_id));

create or replace view cutover_ro.n_users as
select u.id as n_user_id,
       case when rr.t_user_id is not null then 't:' || rr.t_user_id else 'n:' || u.id end as user_ref,
       u.role, u.email, u.username, (u.status = 1) as enabled, (u.deleted_at is not null) as deleted,
       u.quota + u.aff_quota as balance_units, u.quota, u.aff_quota, u.used_quota, u."group" as user_group
  from users u
  left join cutover_ro.reverse_registered rr on rr.n_user_id = u.id
   and rr.handover_id = (select h.handover_id from cutover_ro.handover_state h where h.source_instance = 'fluxgate-sub2api-t');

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
  if not exists (select 1 from pg_roles where rolname = 'cutover_reverse_definer') then
    create role cutover_reverse_definer nologin nosuperuser nocreatedb nocreaterole noinherit;
  end if;
end $$;
alter role cutover_reverse_definer nologin;
-- H1b (security, d857e52): the row policies exclude every member of the writer and of
-- the definer, and the two roles are normalised: no superuser, no BYPASSRLS, no
-- INHERIT, no role creation, no replication. Neither may have members or belong to
-- another role; the file stops here otherwise (remove the membership first; release
-- does not revoke other roles' memberships on its own).
-- Superuser, BYPASSRLS and replication can only be changed by a superuser (PostgreSQL
-- 15); a non-superuser runner checks them and stops if one is set.
alter role cutover_reverse_writer noinherit nocreatedb nocreaterole;
alter role cutover_reverse_definer noinherit nocreatedb nocreaterole;
alter role cutover_reverse_ro noinherit nocreatedb nocreaterole;
do $$
declare m text; su boolean := (select rolsuper from pg_roles where rolname = current_user);
begin
  if su then
    alter role cutover_reverse_writer nosuperuser nobypassrls noreplication;
    alter role cutover_reverse_definer nosuperuser nobypassrls noreplication;
    alter role cutover_reverse_ro nosuperuser nobypassrls noreplication;
  else
    select string_agg(rolname, ', ') into m from pg_roles
     where rolname in ('cutover_reverse_writer', 'cutover_reverse_definer', 'cutover_reverse_ro')
       and (rolsuper or rolbypassrls or rolreplication);
    if m is not null then
      raise exception 'H1b: % has SUPERUSER, BYPASSRLS or REPLICATION; a superuser must remove it first; nothing changed', m;
    end if;
    -- a leftover of an interrupted earlier run of this file (see the function owner below)
    if exists (select 1 from pg_auth_members a where a.roleid = 'cutover_reverse_definer'::regrole and a.member = current_user::regrole) then
      execute format('revoke cutover_reverse_definer from %I', current_user);
    end if;
  end if;
  select string_agg(format('%s in %s', mr.rolname, gr.rolname), ', ' order by gr.rolname, mr.rolname) into m
    from pg_auth_members a join pg_roles gr on gr.oid = a.roleid join pg_roles mr on mr.oid = a.member
   where gr.rolname in ('cutover_reverse_writer', 'cutover_reverse_definer')
      or mr.rolname in ('cutover_reverse_writer', 'cutover_reverse_definer');
  if m is not null then
    raise exception 'H1b: the writer and the definer must have no members and belong to no role (found: %); nothing changed', m;
  end if;
end $$;
-- start from nothing (earlier versions granted table-wide rights)
revoke all on all tables in schema cutover_ro from cutover_reverse_ro, cutover_reverse_writer, cutover_reverse_definer;
revoke all on schema cutover_ro from cutover_reverse_writer, cutover_reverse_definer;
revoke all on all tables in schema public from cutover_reverse_ro, cutover_reverse_writer, cutover_reverse_definer;
revoke all on all sequences in schema public from cutover_reverse_writer, cutover_reverse_definer;
grant usage on schema public to cutover_reverse_writer, cutover_reverse_definer;
grant select (id, username, quota, aff_quota, used_quota, status, deleted_at) on users to cutover_reverse_writer;
grant update (quota, used_quota, status, email, password, deleted_at) on users to cutover_reverse_writer;
grant select (id, user_id, key, name, remain_quota) on tokens to cutover_reverse_writer;
grant update (status, expired_time, remain_quota, unlimited_quota, "group", allow_ips) on tokens to cutover_reverse_writer;
grant insert (user_id, key, status, name, created_time, accessed_time, expired_time, remain_quota, unlimited_quota, "group", allow_ips)
  on tokens to cutover_reverse_writer;
grant select (request_id) on logs to cutover_reverse_writer;
grant insert (user_id, created_at, type, content, username, token_name, model_name, quota, prompt_tokens, completion_tokens,
              use_time, is_stream, channel_id, token_id, "group", request_id, other) on logs to cutover_reverse_writer;
grant usage on sequence tokens_id_seq, logs_id_seq to cutover_reverse_writer;
grant usage on schema cutover_ro to cutover_reverse_writer, cutover_reverse_definer;
grant select on cutover_ro.reverse_scope to cutover_reverse_writer;
-- the definer: what the two functions need, nothing else
grant select (id, username, role) on users to cutover_reverse_definer;
grant insert (username, password, display_name, status, email, quota, used_quota, created_at, aff_code) on users to cutover_reverse_definer;
grant usage on sequence users_id_seq to cutover_reverse_definer;
grant select on cutover_ro.handover_state, cutover_ro.reverse_scope to cutover_reverse_definer;
grant select, insert on cutover_ro.reverse_registered to cutover_reverse_definer;

-- QA H1: the writer's rows. N-old users of the current frozen handover's scope
-- (mapped by receipt, or created by register_t_user for this handover id), never
-- role >= 10 (admin 10, root 100). Empty in any other state, so a finished
-- or archived handover gives the writer nothing (coco/gateway (b)).
-- The functions belong to the definer. A non-superuser runner (N-old's database and
-- table owner with CREATEROLE, security info d857e52) may only give an object to a
-- role it is a member of, and the definer needs CREATE on cutover_ro to own a
-- function there: both are granted for the next statements only and revoked again
-- right after the function grants, so the definer ends with no member and no CREATE.
do $$ begin
  if not (select rolsuper from pg_roles where rolname = current_user) then
    execute format('grant cutover_reverse_definer to %I', current_user);
  end if;
end $$;
grant create on schema cutover_ro to cutover_reverse_definer;
create or replace function cutover_ro.reverse_scope_ids() returns setof bigint
  language sql stable security definer set search_path = pg_catalog, pg_temp as $f$
  select u.id::bigint from public.users u
   where u.role < 10
     and u.id::bigint in (
       select s.n_user_id from cutover_ro.reverse_scope s
         join cutover_ro.handover_state h on h.handover_id = s.handover_id
        where h.source_instance = 'fluxgate-sub2api-t' and h.state = 'new_frozen' and s.n_user_id is not null
       union all
       select r.n_user_id from cutover_ro.reverse_registered r
         join cutover_ro.reverse_scope s on s.handover_id = r.handover_id and s.t_user_id = r.t_user_id and s.n_user_id is null
         join cutover_ro.handover_state h on h.handover_id = r.handover_id
        where h.source_instance = 'fluxgate-sub2api-t' and h.state = 'new_frozen')
$f$;
-- QA H1/H2: the only way to create an N-old user. Only for the frozen handover it is
-- called with, only for a T user in that handover's scope without an N-old id, once
-- per (handover, T user) (a re-run returns the same id). The username is
-- 't2a-<T id>', or 't2a-<T id>-<6 hex>' if that name is taken; the mapping is the
-- ledger row, never the name. The new user gets the column defaults for role and
-- group (common user, 'default'); the insert policy refuses role >= 10.
create or replace function cutover_ro.register_t_user(p_handover text, p_t_user_id bigint, p_username text, p_password text,
    p_display text, p_status integer, p_email text, p_quota bigint, p_used bigint) returns bigint
  language plpgsql volatile security definer set search_path = pg_catalog, pg_temp as $f$
declare h text; nid bigint; uname text; tag text;
begin
  select st.handover_id into h from cutover_ro.handover_state st where st.source_instance = 'fluxgate-sub2api-t' and st.state = 'new_frozen';
  if h is null or h <> p_handover then
    raise exception 'register_t_user: handover % is not the frozen handover', p_handover;
  end if;
  if not exists (select 1 from cutover_ro.reverse_scope s where s.handover_id = h and s.t_user_id = p_t_user_id and s.n_user_id is null) then
    raise exception 'register_t_user: T user % is not a customer registered on T in the scope of handover %', p_t_user_id, h;
  end if;
  select r.n_user_id into nid from cutover_ro.reverse_registered r where r.handover_id = h and r.t_user_id = p_t_user_id;
  if nid is not null then return nid; end if;
  tag := substr(md5(h || ':' || p_t_user_id), 1, 6);
  uname := 't2a-' || p_t_user_id;
  if exists (select 1 from public.users u where u.username = uname) then
    uname := left('t2a-' || p_t_user_id || '-' || tag, 20);
    if exists (select 1 from public.users u where u.username = uname) then
      raise exception 'register_t_user: no free username for T user %', p_t_user_id;
    end if;
  end if;
  insert into public.users(username, password, display_name, status, email, quota, used_quota, created_at, aff_code)
  values (uname, coalesce(nullif(p_password, ''), '!reverse-no-password'), coalesce(p_display, ''), p_status, coalesce(p_email, ''),
          p_quota, p_used, extract(epoch from now())::bigint, 't2a' || substr(md5(h || ':' || p_t_user_id), 1, 12))
  returning id into nid;
  insert into cutover_ro.reverse_registered(handover_id, t_user_id, n_user_id) values (h, p_t_user_id, nid);
  return nid;
end $f$;
alter function cutover_ro.reverse_scope_ids() owner to cutover_reverse_definer;
alter function cutover_ro.register_t_user(text, bigint, text, text, text, integer, text, bigint, bigint) owner to cutover_reverse_definer;
revoke all on function cutover_ro.reverse_scope_ids() from public;
revoke all on function cutover_ro.register_t_user(text, bigint, text, text, text, integer, text, bigint, bigint) from public;
grant execute on function cutover_ro.reverse_scope_ids() to cutover_reverse_writer;
grant execute on function cutover_ro.register_t_user(text, bigint, text, text, text, integer, text, bigint, bigint) to cutover_reverse_writer;
-- only now (the function ACLs above are changed as a member of the owner; as a
-- non-member they would be silently skipped)
revoke create on schema cutover_ro from cutover_reverse_definer;
do $$ begin
  if exists (select 1 from pg_auth_members a where a.roleid = 'cutover_reverse_definer'::regrole and a.member = current_user::regrole) then
    execute format('revoke cutover_reverse_definer from %I', current_user);
  end if;
end $$;

-- Row-level security on the three tables the writer touches. Every role that is not
-- a member of the writer or of the definer keeps all rows (fluxgate_cutover_others).
-- H1b: "member", not "named": a role granted the writer (INHERIT or SET ROLE) gets
-- the writer's policies only, never the others' policy (pg_has_role MEMBER counts
-- direct and indirect membership). Superusers, BYPASSRLS roles and the table owner
-- are not subject to RLS at all (M3b: see README §9-18 for backups).
alter table users enable row level security;
alter table tokens enable row level security;
alter table logs enable row level security;
drop policy if exists fluxgate_cutover_others on users;
drop policy if exists fluxgate_cutover_writer_select on users;
drop policy if exists fluxgate_cutover_writer_update on users;
drop policy if exists fluxgate_cutover_definer_select on users;
drop policy if exists fluxgate_cutover_definer_insert on users;
drop policy if exists fluxgate_cutover_others on tokens;
drop policy if exists fluxgate_cutover_writer on tokens;
drop policy if exists fluxgate_cutover_others on logs;
drop policy if exists fluxgate_cutover_writer on logs;
create policy fluxgate_cutover_others on users
  using (not pg_has_role(current_user, 'cutover_reverse_writer', 'MEMBER') and not pg_has_role(current_user, 'cutover_reverse_definer', 'MEMBER'))
  with check (not pg_has_role(current_user, 'cutover_reverse_writer', 'MEMBER') and not pg_has_role(current_user, 'cutover_reverse_definer', 'MEMBER'));
create policy fluxgate_cutover_writer_select on users for select to cutover_reverse_writer
  using (id::bigint in (select cutover_ro.reverse_scope_ids()));
create policy fluxgate_cutover_writer_update on users for update to cutover_reverse_writer
  using (id::bigint in (select cutover_ro.reverse_scope_ids())) with check (id::bigint in (select cutover_ro.reverse_scope_ids()));
create policy fluxgate_cutover_definer_select on users for select to cutover_reverse_definer using (true);
create policy fluxgate_cutover_definer_insert on users for insert to cutover_reverse_definer with check (role < 10);
create policy fluxgate_cutover_others on tokens
  using (not pg_has_role(current_user, 'cutover_reverse_writer', 'MEMBER') and not pg_has_role(current_user, 'cutover_reverse_definer', 'MEMBER'))
  with check (not pg_has_role(current_user, 'cutover_reverse_writer', 'MEMBER') and not pg_has_role(current_user, 'cutover_reverse_definer', 'MEMBER'));
create policy fluxgate_cutover_writer on tokens to cutover_reverse_writer
  using (user_id::bigint in (select cutover_ro.reverse_scope_ids())) with check (user_id::bigint in (select cutover_ro.reverse_scope_ids()));
create policy fluxgate_cutover_others on logs
  using (not pg_has_role(current_user, 'cutover_reverse_writer', 'MEMBER') and not pg_has_role(current_user, 'cutover_reverse_definer', 'MEMBER'))
  with check (not pg_has_role(current_user, 'cutover_reverse_writer', 'MEMBER') and not pg_has_role(current_user, 'cutover_reverse_definer', 'MEMBER'));
create policy fluxgate_cutover_writer on logs to cutover_reverse_writer
  using (user_id::bigint in (select cutover_ro.reverse_scope_ids())) with check (user_id::bigint in (select cutover_ro.reverse_scope_ids()));

do $$ begin
  execute format('grant connect on database %I to cutover_reverse_ro, cutover_reverse_writer', current_database());
  execute format('grant temporary on database %I to cutover_reverse_writer', current_database());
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
--     what ran before the block (schema, roles, grants, functions, row-level security)
--     stays applied; fix the cause and re-run the file (it is re-runnable).
--   - Row-level security (above) is a separate matter: a role that is not the table
--     owner, not a superuser and has no BYPASSRLS gets an error from a plain pg_dump
--     of users, tokens or logs; it needs pg_dump --enable-row-security (README §9-18).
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
