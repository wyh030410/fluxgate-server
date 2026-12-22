-- Newest ADMIN-ORIGINATED change in database sub2api, as "<unix time>|<method> <route>"
-- ("0|-" if none). Read by rollback.sh: a full rollback must not silently go back to a snapshot
-- that is older than the current configuration (QA RUNBOOK-PR50 D2).
-- Source: audit_logs. In sub2api 0.2.31 every POST/PUT/PATCH/DELETE under /api/v1/admin/ is
-- written there by the audit middleware (server/routes/admin.go:31, middleware/audit_log.go:168);
-- the only skipped route, "clear audit logs", writes its own row (admin/audit_log_handler.go:167).
-- updated_at columns are NOT used: the app writes them itself, e.g. the settings
-- claude_code_client_version_synced and openai_codex_client_version_synced (version sync
-- services), default keys added at startup (setting_parse.go:275), email delivery and locale
-- keys, the unsubscribe secret, ops_* runtime defaults, and account runtime state
-- (rate limits, overload, session windows). Those are not configuration an admin made.
-- Failed requests (status >= 400) changed nothing and are ignored. Direct database writes
-- by an operator are not in audit_logs (RUNBOOK section 6).
-- POSTs that the admin console sends just by opening a page are not admin changes either
-- (QA console sweep 2026-12-22: the accounts page posts today-stats/batch, the settings page
-- posts email-template-preview); without this list, looking at the admin console after an
-- upgrade would block the rollback. Only handlers that change no admin configuration are listed
-- (Get*/Preview*). accounts/usage/batch does write: it stores the upstream usage it fetched in the
-- account's runtime cache fields; that is runtime state, like the rate-limit fields above, not a
-- configuration change, so excluding it is still right (security review of 4600c35, item 4)
-- (routes/admin.go: dashboard 296-297, accounts 411-412, settings 583, user-attributes 732).
select coalesce((
  select extract(epoch from created_at)::bigint || '|' || method || ' ' || path
    from public.audit_logs
   where method in ('POST', 'PUT', 'PATCH', 'DELETE')
     and path like '/api/v1/admin/%'
     and coalesce(status_code, 0) < 400
     and path not in ('/api/v1/admin/dashboard/users-usage',
                      '/api/v1/admin/dashboard/api-keys-usage',
                      '/api/v1/admin/accounts/usage/batch',
                      '/api/v1/admin/accounts/today-stats/batch',
                      '/api/v1/admin/settings/email-template-preview',
                      '/api/v1/admin/user-attributes/batch')
   order by created_at desc
   limit 1), '0|-');
