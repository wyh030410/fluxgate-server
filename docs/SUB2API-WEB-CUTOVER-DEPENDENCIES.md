# Web and console cutover: verified dependencies

Status: **blocked on an explicit gateway contract and target SHA**. This is an
inventory, not an API mapping proposal. It records only routes and behaviours
that are present in this checkout at `ca0cb5a0d4089e4f5daa3d8aeab51d0fb05a5501`.

## Scope and invariant

The public site and the authenticated console must share one same-origin
Sub2API gateway after cutover. Existing public URLs must continue to work:
`/`, `/models.html`, `/docs.html`, `/pricing`, `/console`, `/console/topup`,
`/register`, `/purchase`, `/plans`, and `/terms`.

No route may fall through to new-api after its service is disabled. Do not
add a compatibility proxy that translates requests or fabricates response
fields: it would conceal an unverified contract and could change balance,
pricing, or usage semantics.

## Verified current dependencies

| Surface | Current dependency | Evidence | Cutover requirement |
| --- | --- | --- | --- |
| Public model prices | `GET /api/pricing`, with input/output/cache rates interpreted by `web/plaza/plaza.js` | `web/models.html`, `web/plaza/plaza.js` | Gateway must publish a versioned public-price response and documented units, currency, cache categories, group visibility, and unknown-value behaviour. |
| Public status | `GET /api/status` | `web/home.html`, `web/plaza/plaza.js`, `web/brand/fg-auth.js` | Gateway must define the anonymous status response used for branding and feature gates. |
| Login and refresh | `/api/user/login`, `/api/user/login/2fa`, `/api/user/auth/refresh` | `web/brand/fg-auth.js` | Existing static auth code is session-cookie based. It cannot be pointed at Sub2API's bearer-token login without an approved browser-session contract or a rewritten client. |
| Logout | `POST /api/user/auth/logout` plus `X-Auth-Session` | `web/brand/fg-auth.js` | Define logout and cross-tab invalidation semantics before replacement. |
| Current user | `GET /api/user/self` | `web/brand/fg-auth.js`, `web/plaza/plaza.js` | Define identity, role and account-display fields; no field names are assumed here. |
| Console SPA | new-api frontend and its `/api/*` management API | `src/new-api/web/src/features/`, `src/new-api/web/src/lib/legacy-route.ts` | It is not API-compatible with the Sub2API Vue frontend. Preserve legacy URLs via explicit Sub2API frontend routes or a documented adapter after contract approval. |
| Wallet and bills | new-api `/api/user/topup/*`, `/api/user/amount`, payment-provider endpoints | `src/new-api/web/src/features/wallet/api.ts` | Sub2API has payment routes, but response fields, balance ledger meaning, order history and pagination require contract comparison. |
| Per-request usage | new-api console usage-log endpoints | `src/new-api/web/src/features/usage-logs/` | Sub2API exposes authenticated usage routes, but field-by-field usage, cost and cursor/page semantics are not yet verified against Fluxgate requirements. |
| Documentation links | `/docs.html`, `/keys`, `/usage-logs`, `/wallet` | `web/docs.html`, `docs/SITE-NAV.md` | Preserve public documentation and make the linked account pages resolve in the new console. |
| Reverse proxy | catch-all and public API proxy both target `127.0.0.1:3000` | `deploy/nginx/fluxgate`, `deploy/nginx/fluxgate-public.conf` | Replace only after a closed-service test proves no new-api upstream request remains. |
| Desktop authorization | new-api desktop OAuth and token routes | `docs/DESKTOP-LOGIN.md` | Outside the website-only mapping; it needs a separately approved gateway/client contract and must not be silently proxied. |

## Sub2API capabilities observed in this checkout

These are route names only, not a claim that their schemas match Fluxgate:

- Authentication: `/api/v1/auth/login`, `/api/v1/auth/refresh`,
  `/api/v1/auth/logout`, `/api/v1/auth/me` in
  `src/sub2api/backend/internal/server/routes/auth.go`.
- Profile, keys, usage and subscriptions: `/api/v1/user/*`, `/api/v1/keys/*`,
  `/api/v1/usage/*`, `/api/v1/subscriptions/*` in
  `src/sub2api/backend/internal/server/routes/user.go`.
- Payments and orders: `/api/v1/payment/*` in
  `src/sub2api/backend/internal/server/routes/payment.go`.
- The bundled Sub2API frontend uses an Axios client with a bearer token in
  local storage; see `src/sub2api/frontend/src/api/client.ts`. This differs
  materially from the cookie/session flow used by `web/brand/fg-auth.js`.

## Contract inputs required before implementation

1. Gateway repository commit SHA and versioned HTTP contract for public status,
   model pricing, authentication, identity, wallet/balance, invoices/orders,
   usage rows and pagination.
2. A migration decision for existing user accounts, API keys, balances,
   payments, subscriptions and usage history, including reconciliation and
   rollback ownership.
3. The approved browser auth model (cookie session or bearer-token frontend),
   refresh/revocation/cross-tab behaviour, CSRF controls and OAuth callback
   URLs.
4. URL ownership for legacy console paths and the desktop authorization flow.
5. A production-safe Sub2API image digest and data-migration plan. The
   repository's compose configuration is insufficient evidence for either.

## Independent verification plan

Run this only in a disposable F-drive environment with new-api stopped:

1. Start the candidate Sub2API gateway and record its image digest and gateway
   commit SHA.
2. Use a headless browser to visit every legacy public URL and capture a
   redacted network log. Assert no host, upstream or request path reaches
   new-api.
3. Exercise anonymous home, models, documentation and redirect routes. Record
   pricing response units and rendered values without inventing conversions.
4. Create a disposable account, then validate login, refresh, logout and a
   protected-route redirect. Capture only redacted cookies/tokens.
5. With fixture data, validate wallet balance and bills, paginated per-request
   usage, and the corresponding console URLs. Compare count/order/currency and
   page-boundary behaviour against the approved contract.

Items 2--5 are deliberately **not run** by this change: no gateway target SHA,
runtime contract, isolated fixture data or approved migration plan is available
in this checkout.

## First isolated preflight baseline

Gateway supplied `4a49b0aa93a509d75d986c4d2d2596de725e7d78` (Sub2API upstream
`9494105c7e350937a61bd78b3f913a5a10867f58`) is an **offline account/key
preflight**, not a running web-gateway candidate. Its `tools/sub2api-cutover/`
converter intentionally leaves password hashes, sessions, integer quotas and
group/model limits unmapped; it therefore cannot establish web-session
continuity, wallet balance semantics, or a public pricing response.

The baseline was separately checked out at
`F:/OrcaWorkspaces/fluxgate-server/gateway-preflight-4a49b0a`. Local runtime
startup is currently blocked on this worker because Docker is not installed or
on `PATH` (`docker : ... not recognized`); no containers, ports, volumes or
network traffic were created. Once Docker is available, use a unique project,
loopback-only host port and an isolated replacement for the compose override's
external `new-api_default` network; never attach the preflight to that network
or start new-api for this test.

### Simulated browser evidence (not a gateway result)

`tools/site-check/fg-auth-fixture-server.mjs` is an explicit local-only fake
server. It returned a synthetic identity plus session id for the valid case,
which rendered the signed-in account menu; it returned `401` for the expired
case, which rendered the guest header. The fixture refuses credential login and
contains no production token or password. Its screenshot evidence is stored
only in the F-drive task temporary directory and is not a release artifact.

## Fixed production route ownership input

The route ownership source is [PR35's fixed `routes.json`](https://github.com/wyh030410/fluxgate-server/blob/38e13c8d18527ad3b3c33ef3c989821f60424dd8/tools/sub2api-cutover/routes.json),
observed on 2026-12-21. It reports production Sub2API image `0.2.26`, while
this repository source is `0.2.25`; a source build must not be called `0.2.26`
without separate image provenance.

| Paths | Current owner | Cutover result recorded by route source |
| --- | --- | --- |
| `/api/user/*`, `/api/oauth/*`, `/api/v1/desktop/*`, `/api/pricing`, `/api/status` | new-api | No compatible Sub2API route. |
| `/v1/*`, `/pg/chat/completions`, `/dashboard/billing/*` | new-api relay | Requires protocol and billing-contract comparison. |
| `/`, `/models.html`, `/docs.html`, `/brand/*`, `/download/*` | nginx static | Retain the static rule. |
| `/health`, `/api/v1/*`, `/v1/*` | Sub2API admin/pool | Not presently a public `fluxgate.tech` owner. |

The desktop server callback is only `http://127.0.0.1:<port>/callback`.
`fluxgate://` remains client-side only and must never be configured as a
server callback.

## QA fixed-version HTTP samples

Read-only source: `F:/fluxgate-qa-tools/sub2api-20261221/report/ROUTES-SAMPLES.md`
(captured 2026-12-21; all fixture identifiers and credentials are redacted).
These are compatibility evidence, not a mapping proposal.

| Evidence set | What was actually observed | Cutover consequence |
| --- | --- | --- |
| new-api `ca0cb5a` reference at `127.0.0.1:13910` | Anonymous `GET /api/pricing` was `200` JSON; old user, OAuth and desktop routes had the documented API responses; authenticated rows are separately recorded only where fixture credentials were available. | This establishes the legacy surface and response shapes, not a target contract. |
| Sub2API `e106e8f` / 0.2.25 `qa-noembed` at `127.0.0.1:13911` | Bare service had no embedded SPA. Anonymous old `/api/pricing`, `/api/user/*`, `/api/oauth/*`, `/api/v1/desktop/*`, `/dashboard/billing/*`, `/console`, `/login`, `/keys`, and other SPA paths were `404 text/plain`; `/health` and `/api/v1/settings/public` were `200` JSON. | A bare 0.2.25 result neither proves an nginx/SPA result nor provides a legacy endpoint replacement. No old URL may be redirected to it as an API compatibility claim. |
| `/api/v1/settings/public` comparison | Both fixtures returned `200`, but the payloads are different settings surfaces. The Sub2API sample includes login-agreement metadata/documents, while the legacy response contains only its own public settings fields. | `200` does **not** establish field, authentication, pricing, billing, or pagination compatibility. Gateway must publish an approved contract before web code consumes it. |
| PR41 `0d126be` candidate nginx | Its `503` fixed responses for old `/api/pricing` and `/api/status` are configuration evidence only; its 47/47 route rehearsal is path/status smoke evidence only. | Do not treat those results as a running 0.2.25/0.2.26 service, SPA, or feature acceptance. |
| Production | Release route input reports image `0.2.26`; QA exercised repository source `0.2.25` only. | Re-run the isolated checks against the supplied production-candidate digest before any routing change. |

## PR41/PR35 route baseline: final migration SHA still required

Read-only QA source: `F:/fluxgate-qa-tools/sub2api-20261221/report/SUB2API-6abc030.md`,
section 4.  The tested pair was nginx configuration `0d126beeda7e5a19441fb4d7652d40584aa4fb9d`
in front of Sub2API `6abc0309413621a386fe6d60c75df63d20475951` (0.2.25,
`qa-noembed`), on loopback.  These are measurements of that pair, not of an
unprovided final migration SHA.

| Consumer | Method and legacy path | nginx measurement | direct Sub2API measurement | Final migration SHA |
| --- | --- | --- | --- | --- |
| Website | `GET /api/pricing` | `503 application/json` `{error:"pending_contract",retry:true}`, `Retry-After: 600` | `404 text/plain` | Re-test status, type, retry header and approved price fields. |
| Website | `GET /api/status` | `503 application/json` `{error:"pending_contract",retry:true}`, `Retry-After: 600` | `404 text/plain` | Re-test status, type, retry header and approved status fields. |
| Desktop | `GET /oauth/desktop/authorize` | `503 pending_contract` | `404 text/plain` | Re-test consent page/redirect and callback contract. |
| Desktop | `POST /api/v1/desktop/token` | `503 pending_contract`, `Retry-After: 600` | `404 text/plain` | Await final SHA. |
| Desktop | `POST /api/v1/desktop/authorize` | `503 pending_contract`, `Retry-After: 600` | `404 text/plain` | Await final SHA. |
| Desktop | `GET /api/v1/desktop/me` | `503 pending_contract`, `Retry-After: 600` | `404 text/plain` | Await final SHA. |
| Desktop | `POST /api/v1/desktop/revoke` | `503 pending_contract`, `Retry-After: 600` | `404 text/plain` | Await final SHA. |
| Desktop | `GET /api/v1/desktop/studio/catalog` | `503 pending_contract`, `Retry-After: 600` | `404 text/plain` | Await final SHA. |
| Desktop | `GET /api/v1/desktop/studio/overview` | `503 pending_contract`, `Retry-After: 600` | `404 text/plain` | Await final SHA. |
| Desktop | `GET /api/v1/desktop/usage/summary` | `503 pending_contract`, `Retry-After: 600` | `404 text/plain` | Await final SHA. |
| Desktop | `GET /api/v1/desktop/usage/trend` | `503 pending_contract`, `Retry-After: 600` | `404 text/plain` | Await final SHA. |
| Desktop | `GET /api/v1/desktop/usage/models` | `503 pending_contract`, `Retry-After: 600` | `404 text/plain` | Await final SHA. |
| Desktop | `GET /api/v1/desktop/usage/logs` | `503 pending_contract`, `Retry-After: 600` | `404 text/plain` | Await final SHA. |
| Desktop | `POST /api/v1/desktop/keys/ensure` | `503 pending_contract`, `Retry-After: 600` | `404 text/plain` | Await final SHA. |
| Desktop | `POST /api/v1/desktop/workbench/keys` | `503 pending_contract`, `Retry-After: 600` | `404 text/plain` | Await final SHA. |
| Desktop | `POST /api/v1/desktop/workbench/keys/renew` | `503 pending_contract`, `Retry-After: 600` | `404 text/plain` | Await final SHA. |
| Desktop | `POST /api/v1/desktop/workbench/keys/revoke` | `503 pending_contract`, `Retry-After: 600` | `404 text/plain` | Await final SHA. |
| Desktop only | `GET /api/v1/settings/public` | `200` Sub2API JSON | `200` Sub2API JSON | Re-test required fields; old `success: boolean` and `data.support_contacts: []` are absent, so a `200` is not compatibility. |

The website uses only the first two endpoints above (and optional
`/api/perf-metrics/summary`, which measured `404` and is non-blocking); it
does not consume `/api/v1/settings/public`.  No final migration SHA was
supplied at the time of this update, so every final-SHA row remains **pending
verification** in the same isolated nginx-plus-direct test topology.

## Release handoff: injected authentication assets

At commit `78594e7`, deployment source `deploy/nginx/fluxgate` injects, in
this exact order, `gate-v2.js?v=3`, `fg-nav.js?v=5`, then
`fg-auth.js?v=7` into the pre-cutover new-api SPA through `sub_filter`.
Release's read-only isolated report (`F:/fluxgate-build-tmp/cutover-95/reports/
pr34-injection.md`) verified that order in the rendered legacy SPA.  The web
assets now require `gate-v2.js?v=3`, `fg-contract-retry.js?v=1`,
`fg-nav.js?v=5`, then `fg-auth.js?v=8`: the helper must execute before auth
so every consumer parses both numeric and HTTP-date `Retry-After` values from
the same absolute deadline.  Release owns the two pre-cutover SPA injection
locations (`location /` and `@newapi`, source directives currently at lines 78
and 95); both must add the helper and bump auth to v8 together.  This PR does
not modify nginx or any hand-maintained production file.

Static entry points are aligned with that dependency: home and docs load
`fg-contract-retry.js?v=1` before `fg-auth.js?v=8`; models loads the helper,
`plaza.js?v=3`, nav, and auth v8 in that order.  Release reports that plaza
versions v1 and v2 are occupied by old contents; v3 is therefore the next
release value and requires release's final cache check.  `location = /` at line 71
only injects gate v3 and is a separate release-owned legacy behavior.

The QA substitute exercises actual static web assets with synthetic API
responses once per scenario.  Release's old SPA itself made additional status
requests while its own code retried; those are reported separately and are not
evidence that the whole SPA is fixed.  Real new-api SPA/gate sequencing,
human slider completion, and post-cutover Sub2API SPA behaviour remain release
validation items.

## Release route audit supplement (PR41 fixed `0d126be`)

Source: [PR41 ROUTES.md](https://github.com/wyh030410/fluxgate-server/blob/0d126beeda7e5a19441fb4d7652d40584aa4fb9d/deploy/sub2api-cutover/ROUTES.md).
Its 47/47 URL rehearsal is route/status evidence for a candidate nginx file,
not functional acceptance of login, billing, pricing, or account data.

| Release item | Old URL(s) | Candidate target / owner | Evidence | Confirmation still required |
| --- | --- | --- | --- | --- |
| #1 gate and `fg-auth` | `/` and injected SPA pages | Static home with no `gate-v2.js`, `fg-nav.js` or `fg-auth.js` injection until web replaces the new-api cookie flow; preserve `parseTarget` same-origin, `//`-rejecting return-path validation in any replacement. | PR41 route 1 and `nginx/fluxgate-sub2api.conf`; current `web/brand/fg-auth.js`. | Web: whether and how to inject a Sub2API-compatible implementation. |
| #8 public pricing | `/api/pricing` | Fixed JSON 503 `pending_contract`; no Sub2API mapping currently. | PR41 route 8. | Gateway + web: public endpoint path and schema (unit, currency, cache categories, groups, unknowns). |
| #9 public status | `/api/status` | Fixed JSON 503 `pending_contract`; no Sub2API mapping currently. | PR41 route 9. | Gateway + web: anonymous status schema. |
| #15 reset links | `/forgot-password`, `/reset`, `/user/reset`, `/otp` | Sub2API SPA supports `/forgot-password` and `/reset-password`; the other old URLs are unknown SPA routes in the candidate. | PR41 route 15. | Web: explicit redirects/expiry treatment for existing email deep links and legacy reset tokens. |
| #31 / #33 wallet and plans | `/console/topup`, `/wallet`, `/purchase`, `/plans` | Candidate sends all legacy entry points to Sub2API SPA `/purchase`. | PR41 routes 31 and 33. | Web: approve that `/purchase` is the intended balance/top-up/plans destination. |
| #34 usage logs | `/usage-logs`, `/usage-logs/*` | Candidate 302 redirects to Sub2API SPA `/usage`. | PR41 route 34. | Web: approve semantic equivalence and pagination/ledger UX. |
| #36 console deep links | `/playground` -> `/dashboard`; `/chat/*`, `/models`, `/security`, `/redemption-codes`, `/system-settings/*`, `/channels`, `/users`, and similar paths currently fall to Sub2API's unknown SPA route. | PR41 route 36. | Web: provide an explicit keep/redirect/retire list before release. |
| #37 legal pages | `/terms`, `/user-agreement`, `/privacy-policy` | Candidate leaves them to the Sub2API SPA, whose legal route is `/legal/:documentId`; no concrete document IDs are supplied. | PR41 route 37. | Web + owner: actual two protocol document URLs and login-consent ownership. |
