# Fluxgate public site

Static React pages served from the site root of `fluxgate.tech`. Accounts, keys, usage and login belong to the sub2api console on the same origin; this site only links there.

| Page | Source | Data |
| --- | --- | --- |
| `/` (`home.html`) | `src/pages/home.tsx` | model names from `/api/v1/model-plaza` |
| `/models.html` | `src/pages/models.tsx` | `/api/v1/model-plaza` |
| `/docs.html` | `src/pages/docs.tsx`; the text is in `src/docs/zh.html` and `en.html` | none |
| `/playground.html` | `src/pages/playground.tsx` | `/api/v1/keys`, `/v1/models`, `/v1/chat/completions` |
| `/desktop-connect/` | `src/pages/desktop-connect.tsx`, `src/lib/connect.ts` | `/api/v1/auth/me`, `/api/v1/keys`, `/api/v1/groups/available` |

Every page except `/desktop-connect/` also reads `/api/v1/settings/public`, and `/api/v1/auth/me` when the console's login token is in `localStorage`.

```sh
npm ci
SUB2API_URL=http://127.0.0.1:8080 npm run dev   # proxies /api and /v1 to a running sub2api
npm run typecheck && npm test && npm run build  # tests need Node 24+
npm run screenshots -- /path/to/output          # drives installed Chrome against fixture data
```

- The client version, download link and checksum are in `src/lib/links.ts`. Update them with each installer release.
- The top-up dialog in `src/components/TopUp.tsx` uses the same wording as the desktop client. Keep both in step.
- The theme is shared with the console through the `theme` key in `localStorage`.
- `/desktop-connect/` runs inside the console and gives the user's API key to the desktop client on the same computer. `npm run connect-check` tests it in Chrome with the production response headers. Any change to it needs a security review.
- Fixtures are in `tools/site-check/fixtures/`. `tools/site-check/` compares them, the types and the console links with `src/sub2api`, so run it after updating sub2api.

Deployment: [docs/SITE-DEPLOY.md](../docs/SITE-DEPLOY.md).
