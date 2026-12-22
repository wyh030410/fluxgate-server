-- Least-privilege assertions for the cutover roles (gateway / QA re-check). Run as
-- the database owner after the side file and sql/cutover-n3-interface.sql, on T
-- and on N-old. Uses has_*_privilege, which counts what a role gets from PUBLIC
-- too, not only direct grants. One line per check:
--   check|<role>|<object>|<privilege>|expected=<t/f>|actual=<t/f>|ok|MISMATCH
-- and a last line privilege_mismatches=<n>. Rows for objects, columns or roles
-- that do not exist on this side are skipped, so the one file serves T, N-old and
-- S-old. QA M3 (PR #45): PUBLIC keeps CONNECT, USAGE on schema public and EXECUTE
-- on functions (no other login role may lose access), so every role has those;
-- the rows below assert what the cutover roles must not have beyond them.
-- "routine" rows name one function by signature. "role" rows read pg_roles and
-- pg_auth_members, "rls" rows pg_class.relrowsecurity, "policy" rows pg_policies
-- (H1b, security d857e52).
-- Side-aware (QA L1): the side is read from the catalog (T has cutover_ro.t_users,
-- N-old has cutover_ro.n_users, S-old neither), and each role's rows apply only on
-- the sides where that role is meant to have access. Roles are cluster-wide, so on
-- a cluster that holds T and N-old together the other side's rows are skipped.
with e(role, kind, obj, priv, expected) as (values
  -- the verifier: the four interface views, CONNECT, nothing else
  ('cutover_reverse_ro', 'db', '', 'CONNECT', true),
  ('cutover_reverse_ro', 'db', '', 'TEMPORARY', false),
  ('cutover_reverse_ro', 'db', '', 'CREATE', false),
  ('cutover_reverse_ro', 'schema', 'public', 'USAGE', true),   -- from PUBLIC (M3); no table grant
  ('cutover_reverse_ro', 'schema', 'public', 'CREATE', false),
  ('cutover_reverse_ro', 'schema', 'cutover_ro', 'USAGE', true),
  ('cutover_reverse_ro', 'schema', 'cutover_ro', 'CREATE', false),
  ('cutover_reverse_ro', 'table', 'cutover_ro.cutover_n3_keys', 'SELECT', true),
  ('cutover_reverse_ro', 'table', 'cutover_ro.cutover_n3_users', 'SELECT', true),
  ('cutover_reverse_ro', 'table', 'cutover_ro.cutover_writer_handoff', 'SELECT', true),
  ('cutover_reverse_ro', 'table', 'cutover_ro.cutover_n3_interface', 'SELECT', true),
  ('cutover_reverse_ro', 'table', 'cutover_ro.cutover_n3_keys', 'INSERT', false),
  ('cutover_reverse_ro', 'table', 'cutover_ro.cutover_n3_keys', 'UPDATE', false),
  ('cutover_reverse_ro', 'table', 'cutover_ro.handover_state', 'SELECT', false),
  ('cutover_reverse_ro', 'table', 'cutover_ro.n3_keys_src', 'SELECT', false),
  ('cutover_reverse_ro', 'table', 'cutover_ro.t_keys', 'SELECT', false),
  ('cutover_reverse_ro', 'table', 'cutover_ro.t_users', 'SELECT', false),
  ('cutover_reverse_ro', 'table', 'cutover_ro.n_tokens', 'SELECT', false),
  ('cutover_reverse_ro', 'table', 'cutover_ro.n_users', 'SELECT', false),
  ('cutover_reverse_ro', 'table', 'public.users', 'SELECT', false),
  ('cutover_reverse_ro', 'table', 'public.api_keys', 'SELECT', false),
  ('cutover_reverse_ro', 'table', 'public.tokens', 'SELECT', false),
  ('cutover_reverse_ro', 'table', 'public.logs', 'SELECT', false),
  ('cutover_reverse_ro', 'table', 'public.usage_logs', 'SELECT', false),
  ('cutover_reverse_ro', 'routine', 'cutover_ro.register_t_user(text,bigint,text,text,text,integer,text,bigint,bigint)', 'EXECUTE', false),
  ('cutover_reverse_ro', 'routine', 'cutover_ro.reverse_scope_ids()', 'EXECUTE', false),
  ('cutover_reverse_ro', 'table', 'cutover_ro.reverse_scope', 'SELECT', false),
  ('cutover_reverse_ro', 'table', 'cutover_ro.reverse_registered', 'SELECT', false),
  -- the catch-up's T reader: the t_* views, CONNECT, nothing else
  ('cutover_catchup_ro', 'db', '', 'CONNECT', true),
  ('cutover_catchup_ro', 'db', '', 'TEMPORARY', false),
  ('cutover_catchup_ro', 'db', '', 'CREATE', false),
  ('cutover_catchup_ro', 'schema', 'public', 'USAGE', true),   -- from PUBLIC (M3); no table grant
  ('cutover_catchup_ro', 'schema', 'cutover_ro', 'USAGE', true),
  ('cutover_catchup_ro', 'schema', 'cutover_ro', 'CREATE', false),
  ('cutover_catchup_ro', 'table', 'cutover_ro.t_users', 'SELECT', true),
  ('cutover_catchup_ro', 'table', 'cutover_ro.t_keys', 'SELECT', true),
  ('cutover_catchup_ro', 'table', 'cutover_ro.t_usage', 'SELECT', true),
  ('cutover_catchup_ro', 'table', 'cutover_ro.t_users', 'UPDATE', false),
  ('cutover_catchup_ro', 'table', 'cutover_ro.cutover_n3_keys', 'SELECT', false),
  ('cutover_catchup_ro', 'table', 'cutover_ro.handover_state', 'SELECT', false),
  ('cutover_catchup_ro', 'table', 'public.users', 'SELECT', false),
  ('cutover_catchup_ro', 'table', 'public.api_keys', 'SELECT', false),
  ('cutover_catchup_ro', 'table', 'public.usage_logs', 'SELECT', false),
  -- the catch-up's N-old writer: listed columns only, rows by row-level security
  ('cutover_reverse_writer', 'db', '', 'CONNECT', true),
  ('cutover_reverse_writer', 'db', '', 'TEMPORARY', true),
  ('cutover_reverse_writer', 'db', '', 'CREATE', false),
  ('cutover_reverse_writer', 'schema', 'public', 'USAGE', true),
  ('cutover_reverse_writer', 'schema', 'public', 'CREATE', false),
  ('cutover_reverse_writer', 'schema', 'cutover_ro', 'USAGE', true),
  ('cutover_reverse_writer', 'schema', 'cutover_ro', 'CREATE', false),
  ('cutover_reverse_writer', 'table', 'cutover_ro.reverse_scope', 'SELECT', true),
  ('cutover_reverse_writer', 'table', 'cutover_ro.reverse_scope', 'INSERT', false),
  ('cutover_reverse_writer', 'table', 'cutover_ro.reverse_scope', 'UPDATE', false),
  ('cutover_reverse_writer', 'table', 'cutover_ro.reverse_scope', 'DELETE', false),
  ('cutover_reverse_writer', 'table', 'cutover_ro.reverse_registered', 'SELECT', false),
  ('cutover_reverse_writer', 'table', 'cutover_ro.reverse_registered', 'INSERT', false),
  ('cutover_reverse_writer', 'table', 'cutover_ro.handover_state', 'SELECT', false),
  ('cutover_reverse_writer', 'routine', 'cutover_ro.register_t_user(text,bigint,text,text,text,integer,text,bigint,bigint)', 'EXECUTE', true),
  ('cutover_reverse_writer', 'routine', 'cutover_ro.reverse_scope_ids()', 'EXECUTE', true),
  ('cutover_reverse_writer', 'table', 'cutover_ro.cutover_n3_keys', 'SELECT', false),
  ('cutover_reverse_writer', 'table', 'cutover_ro.handover_state', 'UPDATE', false),
  ('cutover_reverse_writer', 'table', 'public.users', 'SELECT', false),
  ('cutover_reverse_writer', 'table', 'public.users', 'UPDATE', false),
  ('cutover_reverse_writer', 'table', 'public.users', 'INSERT', false),
  ('cutover_reverse_writer', 'table', 'public.users', 'DELETE', false),
  ('cutover_reverse_writer', 'table', 'public.users', 'TRUNCATE', false),
  ('cutover_reverse_writer', 'column', 'public.users.id', 'SELECT', true),
  ('cutover_reverse_writer', 'column', 'public.users.password', 'SELECT', false),
  ('cutover_reverse_writer', 'column', 'public.users.email', 'SELECT', false),
  ('cutover_reverse_writer', 'column', 'public.users.quota', 'UPDATE', true),
  ('cutover_reverse_writer', 'column', 'public.users.used_quota', 'UPDATE', true),
  ('cutover_reverse_writer', 'column', 'public.users.status', 'UPDATE', true),
  ('cutover_reverse_writer', 'column', 'public.users.password', 'UPDATE', true),
  ('cutover_reverse_writer', 'column', 'public.users.email', 'UPDATE', true),
  ('cutover_reverse_writer', 'column', 'public.users.deleted_at', 'UPDATE', true),
  ('cutover_reverse_writer', 'column', 'public.users.role', 'UPDATE', false),
  ('cutover_reverse_writer', 'column', 'public.users.role', 'INSERT', false),
  ('cutover_reverse_writer', 'column', 'public.users.group', 'UPDATE', false),
  ('cutover_reverse_writer', 'column', 'public.users.group', 'INSERT', false),
  ('cutover_reverse_writer', 'column', 'public.users.aff_quota', 'UPDATE', false),
  ('cutover_reverse_writer', 'column', 'public.users.access_token', 'UPDATE', false),
  ('cutover_reverse_writer', 'column', 'public.users.access_token', 'SELECT', false),
  ('cutover_reverse_writer', 'column', 'public.users.username', 'UPDATE', false),
  ('cutover_reverse_writer', 'column', 'public.users.username', 'INSERT', false),
  ('cutover_reverse_writer', 'column', 'public.users.password', 'INSERT', false),
  ('cutover_reverse_writer', 'column', 'public.users.role', 'SELECT', false),
  ('cutover_reverse_writer', 'column', 'public.tokens.remain_quota', 'UPDATE', true),
  ('cutover_reverse_writer', 'column', 'public.tokens.status', 'UPDATE', true),
  ('cutover_reverse_writer', 'column', 'public.tokens.key', 'UPDATE', false),
  ('cutover_reverse_writer', 'column', 'public.tokens.user_id', 'UPDATE', false),
  ('cutover_reverse_writer', 'column', 'public.tokens.model_limits', 'UPDATE', false),
  ('cutover_reverse_writer', 'column', 'public.tokens.model_limits_enabled', 'UPDATE', false),
  ('cutover_reverse_writer', 'column', 'public.tokens.key', 'INSERT', true),
  ('cutover_reverse_writer', 'column', 'public.tokens.model_limits', 'INSERT', false),
  ('cutover_reverse_writer', 'table', 'public.tokens', 'DELETE', false),
  ('cutover_reverse_writer', 'column', 'public.logs.request_id', 'INSERT', true),
  ('cutover_reverse_writer', 'column', 'public.logs.quota', 'UPDATE', false),
  ('cutover_reverse_writer', 'column', 'public.logs.content', 'SELECT', false),
  ('cutover_reverse_writer', 'table', 'public.logs', 'DELETE', false),
  ('cutover_reverse_writer', 'table', 'public.top_ups', 'SELECT', false),
  ('cutover_reverse_writer', 'table', 'public.top_ups', 'INSERT', false),
  ('cutover_reverse_writer', 'table', 'public.options', 'SELECT', false),
  ('cutover_reverse_writer', 'table', 'public.channels', 'SELECT', false),
  ('cutover_reverse_writer', 'sequence', 'public.users_id_seq', 'USAGE', false),
  ('cutover_reverse_writer', 'sequence', 'public.users_id_seq', 'UPDATE', false),
  ('cutover_reverse_writer', 'sequence', 'public.tokens_id_seq', 'USAGE', true),
  ('cutover_reverse_writer', 'sequence', 'public.tokens_id_seq', 'UPDATE', false),
  -- the functions' owner: cannot log in; users(id, username, role), a common-user
  -- insert, the ledger; nothing on tokens, logs or other tables
  ('cutover_reverse_definer', 'db', '', 'TEMPORARY', false),
  ('cutover_reverse_definer', 'db', '', 'CREATE', false),
  ('cutover_reverse_definer', 'schema', 'public', 'CREATE', false),
  ('cutover_reverse_definer', 'schema', 'cutover_ro', 'CREATE', false),
  ('cutover_reverse_definer', 'column', 'public.users.role', 'SELECT', true),
  ('cutover_reverse_definer', 'column', 'public.users.password', 'SELECT', false),
  ('cutover_reverse_definer', 'column', 'public.users.access_token', 'SELECT', false),
  ('cutover_reverse_definer', 'column', 'public.users.role', 'INSERT', false),
  ('cutover_reverse_definer', 'column', 'public.users.group', 'INSERT', false),
  ('cutover_reverse_definer', 'column', 'public.users.quota', 'UPDATE', false),
  ('cutover_reverse_definer', 'column', 'public.users.username', 'INSERT', true),
  ('cutover_reverse_definer', 'table', 'public.users', 'DELETE', false),
  ('cutover_reverse_definer', 'table', 'public.tokens', 'SELECT', false),
  ('cutover_reverse_definer', 'table', 'public.tokens', 'INSERT', false),
  ('cutover_reverse_definer', 'table', 'public.logs', 'INSERT', false),
  ('cutover_reverse_definer', 'table', 'cutover_ro.reverse_registered', 'INSERT', true),
  ('cutover_reverse_definer', 'table', 'cutover_ro.reverse_registered', 'DELETE', false),
  ('cutover_reverse_definer', 'table', 'cutover_ro.reverse_scope', 'INSERT', false),
  ('cutover_reverse_definer', 'table', 'cutover_ro.handover_state', 'UPDATE', false),
  ('cutover_reverse_definer', 'sequence', 'public.users_id_seq', 'USAGE', true),
  -- the forward importer's source role (drill/import-ro-role.sql; QA M2): no
  -- secret column, no 2FA or passkey table, no write
  ('cutover_import_ro', 'column', 'public.users.id', 'SELECT', true),
  ('cutover_import_ro', 'column', 'public.users.password', 'SELECT', false),
  ('cutover_import_ro', 'column', 'public.users.password_hash', 'SELECT', false),
  ('cutover_import_ro', 'column', 'public.users.access_token', 'SELECT', false),
  ('cutover_import_ro', 'column', 'public.users.totp_secret', 'SELECT', false),
  ('cutover_import_ro', 'table', 'public.two_fas', 'SELECT', false),
  ('cutover_import_ro', 'table', 'public.two_fa_backup_codes', 'SELECT', false),
  ('cutover_import_ro', 'table', 'public.passkey_credentials', 'SELECT', false),
  ('cutover_import_ro', 'table', 'public.users_pw_backup', 'SELECT', false),
  ('cutover_import_ro', 'table', 'public.users', 'UPDATE', false),
  ('cutover_import_ro', 'table', 'public.users', 'INSERT', false),
  ('cutover_import_ro', 'table', 'public.cutover_source_auth_state', 'SELECT', true),
  ('cutover_import_ro', 'db', '', 'CREATE', false),
  ('cutover_import_ro', 'column', 'public.users.setting', 'SELECT', false),   -- M2b: webhook secret, gotify token, bark URL
  ('cutover_import_ro', 'db', '', 'TEMPORARY', false),                       -- QA N4
  -- QA N1: the writer-state record is release's (owner only); the view is read
  -- through the definer's functions and the interface view, never granted directly
  ('cutover_reverse_writer', 'table', 'cutover_ro.handover_state_rec', 'SELECT', false),
  ('cutover_reverse_writer', 'table', 'cutover_ro.handover_state_rec', 'UPDATE', false),
  ('cutover_reverse_writer', 'table', 'cutover_ro.handover_state_rec', 'INSERT', false),
  ('cutover_reverse_definer', 'table', 'cutover_ro.handover_state_rec', 'UPDATE', false),
  ('cutover_reverse_definer', 'table', 'cutover_ro.handover_state_rec', 'INSERT', false),
  ('cutover_reverse_ro', 'table', 'cutover_ro.handover_state_rec', 'SELECT', false),
  -- H1b: role attributes, memberships, row-level security on the writer's tables
  ('cutover_reverse_writer', 'role', '', 'SUPERUSER', false),
  ('cutover_reverse_writer', 'role', '', 'BYPASSRLS', false),
  ('cutover_reverse_writer', 'role', '', 'INHERIT', false),
  ('cutover_reverse_writer', 'role', '', 'HAS_MEMBERS', false),
  ('cutover_reverse_writer', 'role', '', 'MEMBER_OF_ANY', false),
  ('cutover_reverse_definer', 'role', '', 'SUPERUSER', false),
  ('cutover_reverse_definer', 'role', '', 'BYPASSRLS', false),
  ('cutover_reverse_definer', 'role', '', 'LOGIN', false),
  ('cutover_reverse_definer', 'role', '', 'HAS_MEMBERS', false),
  ('cutover_reverse_definer', 'role', '', 'MEMBER_OF_ANY', false),
  ('cutover_reverse_writer', 'rls', 'public.users', 'ENABLED', true),
  ('cutover_reverse_writer', 'rls', 'public.tokens', 'ENABLED', true),
  ('cutover_reverse_writer', 'rls', 'public.logs', 'ENABLED', true),
  ('cutover_reverse_writer', 'policy', 'public.users.fluxgate_cutover_others', 'EXCLUDES_MEMBERS', true),
  ('cutover_reverse_writer', 'policy', 'public.tokens.fluxgate_cutover_others', 'EXCLUDES_MEMBERS', true),
  ('cutover_reverse_writer', 'policy', 'public.logs.fluxgate_cutover_others', 'EXCLUDES_MEMBERS', true)
),
side as (
  select case when to_regclass('cutover_ro.t_users') is not null then 't'
              when to_regclass('cutover_ro.n_users') is not null then 'n' else 's' end as v
),
rs(role, sides) as (values
  ('cutover_reverse_ro', 'tn'), ('cutover_catchup_ro', 't'), ('cutover_reverse_writer', 'n'),
  ('cutover_reverse_definer', 'n'), ('cutover_import_ro', 'ns')
),
r as (
  select e.*,
    case e.kind
      when 'db' then has_database_privilege(e.role, current_database(), e.priv)
      when 'schema' then has_schema_privilege(e.role, e.obj, e.priv)
      when 'table' then has_table_privilege(e.role, e.obj, e.priv)
      when 'column' then has_column_privilege(e.role, regexp_replace(e.obj, '\.[^.]*$', ''), regexp_replace(e.obj, '^.*\.', ''), e.priv)
      when 'sequence' then has_sequence_privilege(e.role, e.obj, e.priv)
      when 'routine' then has_function_privilege(e.role, e.obj, e.priv)
      when 'role' then (select case e.priv when 'SUPERUSER' then g.rolsuper when 'BYPASSRLS' then g.rolbypassrls
                                           when 'INHERIT' then g.rolinherit when 'LOGIN' then g.rolcanlogin
                                           when 'HAS_MEMBERS' then exists (select 1 from pg_auth_members a where a.roleid = g.oid)
                                           when 'MEMBER_OF_ANY' then exists (select 1 from pg_auth_members a where a.member = g.oid) end
                          from pg_roles g where g.rolname = e.role)
      when 'rls' then (select c.relrowsecurity from pg_class c where c.oid = to_regclass(e.obj))
      -- the others' policy is permissive for all commands and excludes both roles by membership
      when 'policy' then exists (select 1 from pg_policies p
                                  where p.schemaname || '.' || p.tablename || '.' || p.policyname = e.obj
                                    and p.permissive = 'PERMISSIVE' and p.cmd = 'ALL'
                                    and p.qual like '%pg_has_role(CURRENT_USER, ''cutover_reverse_writer''::name, ''MEMBER''::text)%'
                                    and p.qual like '%pg_has_role(CURRENT_USER, ''cutover_reverse_definer''::name, ''MEMBER''::text)%'
                                    and p.with_check = p.qual)
    end as actual
  from e join rs on rs.role = e.role cross join side
  where position(side.v in rs.sides) > 0
    and exists (select 1 from pg_roles where rolname = e.role)
    and case e.kind
          when 'table' then to_regclass(e.obj) is not null
          when 'sequence' then to_regclass(e.obj) is not null
          when 'column' then to_regclass(regexp_replace(e.obj, '\.[^.]*$', '')) is not null
                         and exists (select 1 from pg_attribute where attrelid = to_regclass(regexp_replace(e.obj, '\.[^.]*$', ''))
                                       and attname = regexp_replace(e.obj, '^.*\.', '') and not attisdropped)
          when 'schema' then exists (select 1 from pg_namespace where nspname = e.obj)
          when 'routine' then to_regprocedure(e.obj) is not null
          when 'rls' then to_regclass(e.obj) is not null
          when 'policy' then to_regclass(regexp_replace(e.obj, '\.[^.]*$', '')) is not null
          else true end
)
select line from (
  select 0 as o, format('check|%s|%s|%s|%s|expected=%s|actual=%s|%s', role, kind, coalesce(nullif(obj, ''), current_database()), priv, expected, actual,
                        case when actual = expected then 'ok' else 'MISMATCH' end) as line from r
  union all
  select 1, 'privilege_side=' || (select v from side)
  union all
  select 2, 'privilege_mismatches=' || count(*) filter (where actual is distinct from expected) || ' of ' || count(*) from r
) x order by o, line;
