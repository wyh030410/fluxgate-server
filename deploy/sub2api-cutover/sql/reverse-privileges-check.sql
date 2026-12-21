-- Least-privilege assertions for the cutover roles (gateway / QA re-check). Run as
-- the database owner after the side file and sql/cutover-n3-interface.sql, on T
-- and on N-old. Uses has_*_privilege, which counts what a role gets from PUBLIC
-- too, not only direct grants. One line per check:
--   check|<role>|<object>|<privilege>|expected=<t/f>|actual=<t/f>|ok|MISMATCH
-- and a last line privilege_mismatches=<n>. Rows for objects or roles that do
-- not exist on this side are skipped. "any public function" is true when the
-- role can execute at least one function in schema public.
with e(role, kind, obj, priv, expected) as (values
  -- the verifier: the four interface views, CONNECT, nothing else
  ('cutover_reverse_ro', 'db', '', 'CONNECT', true),
  ('cutover_reverse_ro', 'db', '', 'TEMPORARY', false),
  ('cutover_reverse_ro', 'db', '', 'CREATE', false),
  ('cutover_reverse_ro', 'schema', 'public', 'USAGE', false),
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
  ('cutover_reverse_ro', 'function', 'any public function', 'EXECUTE', false),
  -- the catch-up's T reader: the t_* views, CONNECT, nothing else
  ('cutover_catchup_ro', 'db', '', 'CONNECT', true),
  ('cutover_catchup_ro', 'db', '', 'TEMPORARY', false),
  ('cutover_catchup_ro', 'db', '', 'CREATE', false),
  ('cutover_catchup_ro', 'schema', 'public', 'USAGE', false),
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
  ('cutover_catchup_ro', 'function', 'any public function', 'EXECUTE', false),
  -- the catch-up's N-old writer: listed columns only
  ('cutover_reverse_writer', 'db', '', 'CONNECT', true),
  ('cutover_reverse_writer', 'db', '', 'TEMPORARY', true),
  ('cutover_reverse_writer', 'db', '', 'CREATE', false),
  ('cutover_reverse_writer', 'schema', 'public', 'USAGE', true),
  ('cutover_reverse_writer', 'schema', 'public', 'CREATE', false),
  ('cutover_reverse_writer', 'schema', 'cutover_ro', 'USAGE', false),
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
  ('cutover_reverse_writer', 'column', 'public.users.username', 'INSERT', true),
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
  ('cutover_reverse_writer', 'sequence', 'public.users_id_seq', 'USAGE', true),
  ('cutover_reverse_writer', 'sequence', 'public.users_id_seq', 'UPDATE', false),
  ('cutover_reverse_writer', 'function', 'any public function', 'EXECUTE', false)
),
r as (
  select e.*,
    case e.kind
      when 'db' then has_database_privilege(e.role, current_database(), e.priv)
      when 'schema' then has_schema_privilege(e.role, e.obj, e.priv)
      when 'table' then has_table_privilege(e.role, e.obj, e.priv)
      when 'column' then has_column_privilege(e.role, regexp_replace(e.obj, '\.[^.]*$', ''), regexp_replace(e.obj, '^.*\.', ''), e.priv)
      when 'sequence' then has_sequence_privilege(e.role, e.obj, e.priv)
      when 'function' then exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                                   where n.nspname = 'public' and has_function_privilege(e.role, p.oid, 'EXECUTE'))
    end as actual
  from e
  where exists (select 1 from pg_roles where rolname = e.role)
    and case e.kind
          when 'table' then to_regclass(e.obj) is not null
          when 'sequence' then to_regclass(e.obj) is not null
          when 'column' then to_regclass(regexp_replace(e.obj, '\.[^.]*$', '')) is not null
                         and exists (select 1 from pg_attribute where attrelid = to_regclass(regexp_replace(e.obj, '\.[^.]*$', ''))
                                       and attname = regexp_replace(e.obj, '^.*\.', '') and not attisdropped)
          when 'schema' then exists (select 1 from pg_namespace where nspname = e.obj)
          else true end
)
select line from (
  select 0 as o, format('check|%s|%s|%s|%s|expected=%s|actual=%s|%s', role, kind, coalesce(nullif(obj, ''), current_database()), priv, expected, actual,
                        case when actual = expected then 'ok' else 'MISMATCH' end) as line from r
  union all
  select 1, 'privilege_mismatches=' || count(*) filter (where actual is distinct from expected) || ' of ' || count(*) from r
) x order by o, line;
