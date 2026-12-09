# Fluxgate Agent desktop login (new-api)

The Fluxgate Agent desktop app (`fluxgate_agent`) signs users in through `src/new-api`. The flow is an OAuth-style authorization code grant with PKCE (S256) and a loopback redirect (RFC 8252). The desktop session uses an opaque access token that rotates through a refresh token. The app then uses per-installation relay API keys from new-api's existing token system.

The contract matches the client code in `fluxgate_agent/apps/backend/src/integration/` (`fluxgate.ts`, `fluxgate-workbench-key.ts`), the sign-in window rules in `apps/desktop/src/login-window.ts`, and `docs/LOGIN-FLOW.md` in that repository.

Code: `controller/desktop.go`, `service/desktop_auth.go`, `middleware/desktop_auth.go`, `model/desktop_auth.go`, `router/desktop-router.go`. Frontend: the `/login` route and a full-page return to the consent page (`web/src/routes/(auth)/login.tsx`, `web/src/features/auth/lib/sign-in-route.ts`). Tests: `router/desktop_login_test.go`, plus a real-server end-to-end test in `tools/desktop-login-e2e/`.

## Flow

1. The app opens `GET /oauth/desktop/authorize?client_id=fluxgate-agent&redirect_uri=http://127.0.0.1:<port>/callback&code_challenge=<S256>&code_challenge_method=S256&state=…&install_id_hash=<64 hex>&device_name=…&os=…&app_version=…` in its sign-in window.
   - The server checks `client_id` against `DESKTOP_OAUTH_CLIENT_IDS`. `redirect_uri` must be exactly `http://127.0.0.1:<port>/callback`, with no query, fragment or user info. If either check fails, the page shows an error and never redirects.
   - If the other parameters are bad (for example the method is not `S256`, the challenge is malformed, or `state` is missing), the server redirects to the callback with `error=invalid_request&state=…`.
   - Otherwise it serves a server-rendered consent page with a nonce CSP, `frame-ancestors 'none'` and `no-store`.
2. The page script calls `POST /api/user/auth/refresh`, the same call the web console makes on load, using the HttpOnly refresh cookie.
   - **Signed out:** the script goes to `/login?redirect=<consent URL>`. `/login` renders the normal sign-in page; `/sign-in` stays unchanged. After a successful login, the SPA does a full-page navigation back to `/oauth/desktop/authorize…`.
   - **Signed in:** the page shows the account and device, plus *Allow* and *Deny* buttons.
3. *Allow* or *Deny* calls `POST /api/v1/desktop/authorize` with `Authorization: Bearer <web access token>` and the request parameters plus `decision`. This route needs a browser login session; personal access tokens are rejected with `403 AUTH_SESSION_REQUIRED`, and an unknown `client_id` returns `400 DESKTOP_CLIENT_INVALID`. It answers `{data:{redirect_url}}`, which is one of:
   - `…/callback?code=…&state=…`
   - `…?error=access_denied&state=…`
   
   The code lasts `DESKTOP_AUTH_CODE_TTL_SECONDS` (default 120 s) and is usable once. It is bound to the user, `client_id`, `redirect_uri` and `code_challenge`, and only its SHA-256 hash is stored.
4. The app exchanges the code at `POST /api/v1/desktop/token`, then calls `GET /api/v1/desktop/me`, `GET /api/v1/desktop/studio/catalog` and `POST /api/v1/desktop/keys/ensure` for each client kind the catalog needs. The gateway offers only Claude desktop keys, so the served catalog only ever needs `studio_claude`.

The desktop sign-in window only allows `/login` and `/oauth/desktop/authorize` on the site origin, and it blocks navigations to `/api/*`. The consent page uses only `fetch` calls to `/api/*` (not navigations) and finishes with a navigation to the loopback callback, so it stays within those rules.

**Known limitations:**
- If a user has two-factor authentication (2FA) enabled, the SPA navigates to `/otp`. The sign-in window opens that path in the system browser, so 2FA accounts cannot finish in the window. Supporting this needs a client change: allow `/otp`.
- OAuth sign-in buttons (GitHub and others) leave the site origin and are blocked by the window. Password and passkey login work.

## Endpoints

On success, every endpoint answers `{"success":true,"message":"","data":{…}}`. Errors look like `{"success":false,"reason":"<CODE>","message":"…"}`; the token endpoint also sets `"error":"<oauth code>"`. Desktop responses carry `Cache-Control: no-store`.

| Method and path | Auth | Purpose |
| --- | --- | --- |
| `GET /oauth/desktop/authorize` | none (page) | Consent page (described above). |
| `POST /api/v1/desktop/authorize` | web session bearer | Consent decision. Returns `{redirect_url}`. |
| `POST /api/v1/desktop/token` | none | `grant_type=authorization_code` (`client_id`, `code`, `code_verifier`, `redirect_uri`) or `grant_type=refresh_token` (`client_id`, `refresh_token`). Accepts JSON or form bodies. |
| `GET /api/v1/desktop/me` | desktop bearer | `{user:{id, username, email (masked a***@domain), avatar_url:null}}` |
| `POST /api/v1/desktop/revoke` | desktop bearer | Sign out: revokes this desktop session. |
| `POST /api/v1/desktop/keys/ensure` | desktop bearer | `{client_kind: "studio_claude"}` returns `{key:"sk-…", key_id, client_kind}`. Any other `client_kind` returns `400 DESKTOP_CLIENT_KIND_UNSUPPORTED`. |
| `GET /api/v1/desktop/studio/catalog` | desktop bearer | Catalog document, reduced to Claude entries; see configuration below. |
| `GET /api/v1/desktop/studio/overview` | desktop bearer | `{as_of, balance:{available, currency, quota}}` |
| `GET /api/v1/desktop/usage/summary` | desktop bearer | Usage totals for the requested range. |
| `GET /api/v1/desktop/usage/trend` | desktop bearer | Array of daily usage totals, oldest first. |
| `GET /api/v1/desktop/usage/models` | desktop bearer | Array of per-model usage totals. |
| `GET /api/v1/desktop/usage/logs` | desktop bearer | Paginated consumption log, newest first. |
| `POST /api/v1/desktop/workbench/keys` | desktop bearer | Issues a short-lived workbench key. See the workbench keys section. |
| `POST /api/v1/desktop/workbench/keys/renew` | desktop bearer | `{key_id}` returns `{key_id, expires_at, renew_after}` |
| `POST /api/v1/desktop/workbench/keys/revoke` | workbench key **or** desktop bearer | `{key_id, reason}`. A workbench key can revoke only itself. |
| `GET /api/v1/settings/public` | none | Support contacts and reachability probe; see configuration below. |

### Token endpoint

A successful exchange or refresh returns:

```json
{"data":{"access_token":"fgd_at_…","refresh_token":"fgd_rt_…","token_type":"Bearer","expires_in":3600,
 "access_expires_at":"2026-12-07T22:00:00Z","session_expires_at":"2027-03-07T21:00:00Z",
 "user":{"id":2,"username":"…","email":"a***@example.com","avatar_url":null}}}
```

- **Authorization code exchange.** The code is marked used *before* it is verified, so any failed attempt (wrong verifier, wrong `redirect_uri`, wrong `client_id`, expired code) also burns it. Failures return `400 invalid_grant` with reason `DESKTOP_CODE_INVALID`. Replaying a redeemed code also revokes the session that code produced.
- **Refresh.** Each refresh rotates both tokens. The session lifetime is absolute: `session_expires_at` never moves, and it defaults to 90 days. Reusing an old refresh token revokes the session. An invalid or ended session returns `401 invalid_grant` with reason `DESKTOP_SESSION_REVOKED`; the client clears its session on 401.
- **Invalidation.** A session ends when:
  - the user signs out (`revoke`)
  - the user is deleted
  - the user's `auth_version` changes, for example after a password change or an admin "log out everywhere"
- **Handoff.** `grant_type=handoff` (the client's `FLUXGATE_STUDIO_HANDOFF_CODE`) is not implemented. It returns `400 unsupported_grant_type` with reason `DESKTOP_GRANT_UNSUPPORTED`.
- **Client and body errors.** An unknown `client_id` returns `400 invalid_client` with reason `DESKTOP_CLIENT_INVALID`. A body that cannot be parsed returns `400 invalid_request` with reason `DESKTOP_REQUEST_INVALID`. An unexpected server failure on any desktop endpoint returns `500 server_error` with reason `DESKTOP_INTERNAL_ERROR`.
- **Bearer errors.** Desktop-bearer endpoints return 401 with one of these reasons: `DESKTOP_TOKEN_MISSING`, `DESKTOP_TOKEN_INVALID`, `DESKTOP_TOKEN_EXPIRED`, `DESKTOP_SESSION_REVOKED`.

### Keys

- **Claude only.** `keys/ensure` issues keys only for `client_kind` `studio_claude`. Any other value returns `400 {"success":false,"reason":"DESKTOP_CLIENT_KIND_UNSUPPORTED","message":"only client_kind studio_claude is offered"}` and creates nothing. This includes `studio` (platform media), `studio_openai` and unknown values. A body that is not JSON returns `400 DESKTOP_REQUEST_INVALID`. The client records the reason as a key issue for that kind and carries on.
- **Earlier kinds.** Earlier builds also issued `studio` and `studio_openai` keys. Their `desktop_keys` rows and `Fluxgate Agent (studio)` / `Fluxgate Agent (studio_openai)` tokens are left in place and ignored by every desktop endpoint. Users or admins can delete those tokens from the token page.
- `keys/ensure` keeps one ordinary new-api token per *(user, installation)* for `studio_claude`. The installation is the `install_id_hash` from the authorize request, stored on the session. The token is named `Fluxgate Agent (studio_claude)` and appears on the user's token page. It has unlimited token quota, so spending is limited by the user's own balance, and it never expires. Repeated calls return the same key.
- If the user deleted the token, the next call creates a new one.
- `409 {"reason":"DESKTOP_KEY_UNAVAILABLE"}` is returned when any of these hold:
  - the user is not enabled
  - the user has no quota (`quota <= 0`)
  - an admin disabled the token
  - the user is at `MaxUserTokens`
  
  The client drops its cached key on this response.
- Rate limit: `DESKTOP_KEY_RATE_LIMIT` requests per `DESKTOP_KEY_RATE_LIMIT_DURATION` seconds per user (default 30 per 60 s), shared with the workbench issue and renew routes. Over the limit, the server answers `429` with `Retry-After`. Redis is used when it is configured; otherwise the limit is counted in memory.

### Workbench keys

- **Issue.** The request body is `{purpose:"model_gateway", audience:"fluxgate-gateway:workbench", install_id, client, ttl_seconds}`. Each call replaces that installation's previous workbench key. The new key is a new-api token named `Fluxgate Agent Workbench` that expires after `ttl_seconds`, clamped to between 5 minutes and 7 days (default 12 h).
- **Issue response.** `{key, key_id, user_id, purpose, audience, group, issued_at, expires_at, renew_after, models:[{id}]}`.
- **Renew.** Extends the key by 12 h.
- **Renew errors.**
  - `403 WORKBENCH_KEY_REVOKED`: the key was revoked.
  - `410 WORKBENCH_KEY_EXPIRED`: the key had already expired.
  - `404 WORKBENCH_KEY_NOT_FOUND`: no such key for this user.
- **Issue errors.** `400 WORKBENCH_PURPOSE_INVALID`: `purpose` or `audience` is not the value above. `400 WORKBENCH_INSTALL_INVALID`: `install_id` is malformed.
- **Revoke.** Deletes the token and records the revocation. When the caller authenticates with a workbench key for a different `key_id`, the server returns `403 WORKBENCH_KEY_MISMATCH`.

## Configuration (environment variables)

| Variable | Default | Meaning |
| --- | --- | --- |
| `DESKTOP_OAUTH_CLIENT_IDS` | `fluxgate-agent` | Comma-separated allowed `client_id`s. |
| `DESKTOP_AUTH_CODE_TTL_SECONDS` | `120` | Authorization code lifetime. |
| `DESKTOP_ACCESS_TOKEN_TTL_SECONDS` | `3600` | Desktop access token lifetime. |
| `DESKTOP_SESSION_TTL_SECONDS` | `7776000` (90 d) | Absolute desktop session lifetime. |
| `DESKTOP_KEY_RATE_LIMIT` / `DESKTOP_KEY_RATE_LIMIT_DURATION` | `30` / `60` | Key issuance limit per user. |
| `DESKTOP_STUDIO_CATALOG` or `DESKTOP_STUDIO_CATALOG_FILE` | unset | JSON catalog served at `/api/v1/desktop/studio/catalog`, reduced to Claude entries (see below). |
| `DESKTOP_PUBLIC_SETTINGS` or `DESKTOP_PUBLIC_SETTINGS_FILE` | unset (`{"support_contacts":[]}`) | JSON served at `/api/v1/settings/public`, for example `{"community_qq_group":"…","support_contacts":[{"kind":"email","value":"…"}]}`. |

The file variants are read on every request, so you can edit the file without restarting. Mount the file read-only into the container.

**Catalog.** The client provisions platform models only from the catalog, and it calls `keys/ensure` only for the client kinds the catalog lists. The catalog describes Claude only. Before serving it, the server:
- keeps only `platform_text` entries with `"client_kind":"studio_claude"` and `"protocol":"anthropic"`, and drops every other entry, including ones that are not JSON objects
- empties `image` and `video`
- removes `platform_text_default` when it names a dropped entry

The number of dropped entries is written to the server log. This keeps the client from asking for kinds that `keys/ensure` rejects.

If no catalog is configured, the server answers `{"enabled":false,"platform_text_enabled":false,…}`: users can sign in, but no keys are issued. Here is an example:

```json
{
  "version": "2026-12-07",
  "enabled": true,
  "platform_text_enabled": true,
  "platform_text_requires_paid": true,
  "gateway_base_url": "https://fluxgate.tech",
  "image": [],
  "video": [],
  "platform_text": [
    {"id": "claude-sonnet", "label": "Claude Sonnet", "protocol": "anthropic", "client_kind": "studio_claude", "model": "claude-sonnet-4-5"},
    {"id": "claude-opus", "label": "Claude Opus", "protocol": "anthropic", "client_kind": "studio_claude", "model": "claude-opus-4-1"}
  ],
  "platform_text_default": "claude-sonnet",
  "links": {"purchase": "https://fluxgate.tech/console/topup"}
}
```

`version` is computed from the content when it is omitted. `gateway_base_url` defaults to the system setting `ServerAddress`, so set `ServerAddress` to `https://fluxgate.tech` in the admin console.

**Image and video entries.** Platform media would need `studio` keys, which the gateway no longer issues, so the server always serves `image` and `video` as empty lists. (The client's platform media also needs a `/studio/v1/media/tasks` API that new-api does not have.)

## Account usage

All four routes read the signed-in user's recorded consumption logs. Summary and
models accept `range=today|7d|30d|month`; trend accepts `range=7d|30d`. The default
is `7d`. Ranges are calendar days in UTC+08:00 and include today; `month` starts
on the first day of the current month.

Summary returns `{requests,input_tokens,output_tokens,cost,balance_cost}` in
`data`. Trend adds `date` (`YYYY-MM-DD`) to each day's totals, and models adds
`model` to each model's totals. Costs use recorded quota converted to CNY at the
configured rate. `balance_cost` excludes subscription-funded requests.

Logs accept `page` (default 1), `page_size` (default 50, maximum 100), and an
optional `client_kind=studio` (`studio_claude` is also accepted). This filter
matches the desktop Claude token name saved in the log. `data` is
`{items,total}`; each item includes `id`, RFC 3339 `created_at`, `model`,
`input_tokens`, `output_tokens`, `cost`, `client_kind` (`studio` or `other`),
and `billing_type` (1 for subscription, 0 otherwise). Invalid ranges and
pagination return `400 DESKTOP_REQUEST_INVALID`.

## Not implemented

The client also calls the following routes:
- `GET /api/v1/desktop/subscriptions`
- `GET|PUT /api/v1/desktop/billing/fallback`

The spec sources do not define their response shapes. They fall through to new-api's API 404, and the client shows an error message for those panels. The same applies to the `/studio/v1/media/tasks` media API.

## Deployment

1. **Build an image.** The live site runs the pinned upstream image, so this feature needs a custom new-api image. The upstream Dockerfile also builds the web frontend.

   ```sh
   cd src/new-api
   docker build -t fluxgate/new-api:desktop-login-<git-sha> .
   ```

2. **Point Compose at it.** On the server, set `NEW_API_IMAGE=fluxgate/new-api:desktop-login-<git-sha>` in `/home/ubuntu/new-api/.env`, or push the image to a registry and use its digest.
3. **Add the variables.** Put the `DESKTOP_*` variables you need in the `environment:` list of `deploy/new-api/docker-compose.yml`. At minimum, configure a catalog.
4. **Validate and restart.** Run `docker compose config -q`, then `docker compose up -d new-api`.
5. **Check the nginx config.** No change is needed: `location /` already proxies `/oauth/desktop/authorize`, `/login` and `/api/v1/*`. The `sub_filter` that injects `/brand/gate-v2.js` into HTML is blocked on the consent page by its CSP, which allows only nonce scripts. The page works without that script.
6. **Check cookie security.** Keep `SESSION_COOKIE_SECURE=true` in production, which is new-api's recommendation. The consent page's refresh call is same-origin, so the origin guard accepts it.

### Database migration

- **New tables.** Startup `AutoMigrate` creates three new tables, using new-api's normal migration on SQLite, MySQL and PostgreSQL:
  - `desktop_auth_codes`
  - `desktop_sessions`
  - `desktop_keys`
- **Existing tables.** No existing table or column changes. Desktop keys are ordinary rows in `tokens`.
- **Rollback.** Rolling back to the old image leaves the three tables unused. Drop them by hand if you want them gone.
- **Back up first.** Take the usual PostgreSQL backup before switching images.

### Test

- **Go tests:**

  ```sh
  cd src/new-api
  go test ./router/ -run 'Desktop|AccessTokenRouteRules'
  ```

- **End-to-end:** this test builds the real binary and drives it with the Fluxgate Agent client code. It needs `fluxgate_agent` with its `node_modules` installed.

  ```sh
  NEW_API_BIN=<path to built new-api> FLUXGATE_AGENT_DIR=<fluxgate_agent checkout> \
    node --test tools/desktop-login-e2e/real-gateway.test.mjs
  ```

  The test starts new-api on a random port with a temporary SQLite database and creates a test user. It then simulates the consent page (signed out, then `/login`, web login, session refresh, approve) and the loopback callback. Finally it checks:
  - the token, `/me` and catalog calls; the configured catalog also lists media and OpenAI entries, and the served one must contain only the Claude entry
  - `409` without quota, then `keys/ensure` after the admin adds quota
  - that the client gets exactly one `studio_claude` key and one active Anthropic text config
  - that `keys/ensure` rejects `studio`, `studio_openai` and other kinds with `400 DESKTOP_CLIENT_KIND_UNSUPPORTED`
  - key reuse, refresh rotation, key recovery and logout revocation
- **Other databases:** set `E2E_SQL_DSN` to run the same test against MySQL or PostgreSQL.  Without `NEW_API_BIN` and `FLUXGATE_AGENT_DIR` the test is skipped, not failed.
- **Contract check:** `node --test tools/contract-check/` fails when a route registered in `router/*desktop*.go` is missing from the Endpoints table above (or the table lists a route that is not served), or when a reason code returned by the desktop controller, middleware, service or model files is not mentioned in this document. With `FLUXGATE_AGENT_DIR` set it also prints the client paths and reason codes the server does not provide; `CONTRACT_STRICT_AGENT=1` turns that report into a failure.

### Security notes

These notes follow OWASP ASVS 4.0.3: V2 (authentication), V3 (session management), V13.2 (RESTful) and V51 (OAuth).

- **Codes and PKCE.** Authorization codes are single use, expire after 120 s, and are bound to the client, the redirect URI and a PKCE S256 challenge. The verifier is compared in constant time. A replayed code revokes the session it produced.
- **Token storage.** Access tokens, refresh tokens and codes are 256-bit random values. Only their SHA-256 hashes are stored.
- **Session lifetime.** Refresh tokens rotate, and reuse is detected. Sessions have an absolute lifetime and are bound to the user's `auth_version`.
- **Consent page.** Consent always needs an explicit click. The page sets CSP, `frame-ancestors 'none'`, `Referrer-Policy: no-referrer` and `no-store`. Bad `client_id` and `redirect_uri` values are never redirected to.
- **Decision endpoint.** The endpoint authenticates with the bearer token from the session refresh, never with a cookie, so it is not exposed to CSRF. Personal access tokens are rejected.
- **Anonymous endpoints.** `POST /api/v1/desktop/token` and `POST /api/v1/desktop/workbench/keys/revoke` are limited per client IP with the critical limits (`CRITICAL_RATE_LIMIT_ENABLE`, 20 requests per 20 minutes by default). They use their own bucket, so desktop refreshes and web console logins from the same address do not use up each other's budget. Their request bodies are capped at `ANONYMOUS_REQUEST_BODY_LIMIT_KB` (default 512 KB); a larger body gets `413`.
- **Gaps.** No audit-log entries are written yet for desktop sign-ins or key issuance. Users have no UI to list or revoke desktop sessions. Changing the password ends desktop sessions, but the `studio_claude` key stays valid until the token is deleted. See `docs/SERVER-SECURITY-AUDIT.md`.
