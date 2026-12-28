# Fluxgate public site

Static React pages served from the site root of `fluxgate.tech`. Accounts, keys, usage and login belong to the sub2api console on the same origin; this site only links there.

| Page | Source | Data |
| --- | --- | --- |
| `/` (`home.html`) | `src/pages/home.tsx` | `/api/v1/model-plaza` |
| `/models.html` | `src/pages/models.tsx` | `/api/v1/model-plaza` |
| `/docs.html` | `src/pages/docs.tsx`; the text is in `src/docs/zh.html` and `en.html` | none |
| `/playground.html` | `src/pages/playground.tsx`, `src/lib/keys.ts`, `src/lib/chat.ts` | `/api/v1/keys`, `/v1/models`, `/v1/chat/completions` |

The playground is closed while the sold group accepts Claude Code only: `CLAUDE_CODE_ONLY` in `playground.tsx` is true, so the page shows a notice and reads no keys. The endpoints above apply once it is reopened together with `claude_code_only` in `deploy/sub2api/ops/admin-config.sh`.

The home page, the docs and the first steps in the console (`public/site/console-8/console.js`, with a copy of the rules) also read `/client/latest.json` and offer the Windows client it describes (`src/lib/client.ts`, `src/components/ClientDownload.tsx`). When the file is missing or breaks a rule, they show nothing about a client and lead to an API key and the terminal. Phones get the address to open on a computer instead of the installer; on a Mac or Linux the first screen leads to the guide for the terminal. The values are shown as JSX text, never through the `{{...}}` placeholders of the docs.

Every page also reads `/api/v1/settings/public`, `/api/v1/model-plaza`, and `/api/v1/auth/me` when the console's login token is in `localStorage`.

```sh
npm ci
SUB2API_URL=http://127.0.0.1:8080 npm run dev   # proxies /api and /v1 to a running sub2api
npm run typecheck && npm test && npm run build  # tests need Node 24+
npm run screenshots -- /path/to/output          # drives Chrome against fixture data; CI runs it too
```

- The yuan prices use `CNY_PER_USD` in `src/lib/price.ts`, the owner's fixed number of yuan per US dollar of balance. `public/site/console-8/console.js` has the only copy, and a test compares the two. It only affects what is shown. `tools/site-check` fails when it is not a positive number.
- The discount in the texts is computed from the prices and multiplier sub2api returns. It is left out when a model has no official price or is not cheaper. In the docs, write `{{discount}}` and `{{cnyRate}}`.
- The site is dark only. `public/site/theme-3.js` makes the console dark too for visitors who have not chosen a theme there; the choice is the console's `theme` key in `localStorage`.
- `src/lib/models.ts` holds the featured models and the test results with their sources. Check every number at its source before changing it. A featured model that the plaza does not list is shown as not on sale.
- Headings use `src/assets/heading.woff2`, Noto Serif SC (SIL Open Font License 1.1) reduced to the characters in `src/`. After adding text, `tools/site-check` may ask you to run `scripts/subset-font.py`.
- The pixel pet (`src/components/Pet.tsx`) is on the home, model and docs pages, not on the playground, which handles a key. Visitors can hide it.
- `scripts/draw-pixels.py` (needs Pillow) draws all other pixel art: the town and train on the home page, the provider card, the cards of the featured models, the footer and the icons.
- The console starts in Chinese whatever the language of the browser, until the visitor chooses English in its header. `console.js` also puts the texts that sub2api has in English only into Chinese; a test looks for each of them in sub2api, so after an upgrade it names those that have changed.
- Browsers keep the files of `public/site/console-8/` for a long time. After a change, rename the folder to the next number, also in the nginx configuration and in `tools/deploy-check/`.
- Animations stop when the system asks for reduced motion.
- The playground handles the user's API key. Keep replies as plain text, and keep only the selected key in memory. Changes to it need a security review.
- Fixtures are in `tools/site-check/fixtures/`. `tools/site-check/` compares them, the types and the console links with `src/sub2api`, so run it after updating sub2api.

Deployment: [docs/SITE-DEPLOY.md](../docs/SITE-DEPLOY.md).
