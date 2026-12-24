# Fluxgate API Gateway

This repository contains the source code and deployment configuration for `fluxgate.tech`. Production runs on an Ubuntu server. Deployments are manual, so pushing a commit to GitHub does not update the live site.

## Repository layout

| Path | Contents |
| --- | --- |
| `site/` | The public website: home page, model prices, documentation and a playground that is currently closed (React, built to static files). It reads the sub2api API and links to the sub2api console. Nginx serves the build output from `/var/www/fluxgate/`; see [docs/SITE-DEPLOY.md](docs/SITE-DEPLOY.md). |
| `src/new-api/` | Full source from `QuantumNous/new-api` at revision `04dfcbb7128982d78b63a2ecb15f6d20c7305f44`, matching the production image. |
| `src/sub2api/` | Full source from `Wei-Shaw/sub2api` at revision `9494105c7e350937a61bd78b3f913a5a10867f58`, matching the production image. |
| `deploy/new-api/` | Docker Compose configuration for `/home/ubuntu/new-api/`. |
| `deploy/sub2api/` | The fresh sub2api stack (sub2api + PostgreSQL + Redis, pinned images): `compose.yml`, `.env.example`, `ops/` (backup, restore drill, upgrade, rollback, monitor). Plan: `deploy/sub2api/PLAN.md`; commands: `deploy/sub2api/RUNBOOK.md`. The S-old Compose files for `/home/ubuntu/sub2api/` (base + override) are in `deploy/sub2api/s-old/`. |
| `deploy/nginx/` | Site configuration for `/etc/nginx/sites-enabled/fluxgate` and the snippet at `/etc/nginx/snippets/fluxgate-public.conf`. |
| `docs/` | Operations checklist, `RELEASE.md` (release and rollback runbook) with the `release-log.md` template, and `DESKTOP-LOGIN.md`, the Fluxgate Agent desktop login contract implemented in `src/new-api` (endpoints, configuration, deployment). |
| `tools/desktop-login-e2e/` | End-to-end test that drives a locally built new-api with the Fluxgate Agent client code. |
| `tools/contract-check/` | Checks that `docs/DESKTOP-LOGIN.md` lists every desktop route and error reason in `src/new-api`, and optionally reports drift against a `fluxgate_agent` checkout. |
| `tools/site-check/` | Checks `site/` against the sub2api source (console links, response fields) and holds the API fixtures. |
| `tools/deploy-check/` | `docker compose config` and `nginx -t` for `deploy/`, without a server. |
| `.github/workflows/` | CI. The workflows under `src/*/.github/` are upstream copies; GitHub does not run them. |

## Checks and CI

GitHub Actions runs these on every pull request and on pushes to `main`:

| Workflow | Runs when | What it checks |
| --- | --- | --- |
| `repo checks` | always | `node --test 'tools/**/*.test.mjs'` (desktop contract, `site/`), the `site/` type check, tests and build, `tools/deploy-check/check.sh`, actionlint |
| `new-api` | `src/new-api/**` changes | gofmt on changed files, `go vet`, `go build`, desktop login tests, `make test`; web `bun check -b` and `bun run test` (4 shards) |
| `security` | always; weekly | gitleaks on the new commits; govulncheck on both Go modules (weekly or manual) |

Run the same checks locally from the repository root:

```sh
node --test 'tools/**/*.test.mjs'          # Node 22+; no install step
(cd site && npm ci && npm run typecheck && npm test && npm run build)   # Node 24+
sh tools/deploy-check/check.sh             # needs Docker
(cd src/new-api && mkdir -p web/dist && touch web/dist/index.html && go vet ./... && make test)
(cd src/new-api/web && bun install --frozen-lockfile && bun check -b && bun run test)
```

When you add or change a desktop route or error reason in `src/new-api`, update the Endpoints table or the reason list in `docs/DESKTOP-LOGIN.md` in the same pull request; the contract check fails otherwise. To compare with the client, set `FLUXGATE_AGENT_DIR=<fluxgate_agent checkout>` when running the Node tests.

`src/sub2api` is unmodified upstream code and has no CI job here; add one when Fluxgate starts changing it.

## Maintenance

### Publish the website

Build `site/` and upload `site/dist/` as described in [docs/SITE-DEPLOY.md](docs/SITE-DEPLOY.md).

After changing the Nginx configuration, run `nginx -t` on the server. Reload Nginx only after the check passes.

### Update an application

Record every production change and know how to undo it before you start: see [docs/RELEASE.md](docs/RELEASE.md) for recording versions, post-release checks, rollback and the release log.

Both applications default to the image digests recorded when this repository was created. To deploy backend or built-in frontend changes, build an image using the upstream Dockerfile in the corresponding `src/` directory. Set `NEW_API_IMAGE` or `SUB2API_IMAGE` to the new image, then run `docker compose config -q` in the corresponding project directory on the server before deploying.

Start the `new-api` project first so it creates the `new-api_default` network, then start `sub2api`. Keep the existing Compose project names, directories, and volumes. The Sub2API override pins PostgreSQL to major version 17 to match production. Both application ports bind to the loopback interface by default.

## Fresh install checklist

After deploying on a new or wiped server, the database is empty, so these new-api options must be set in the admin console (System Settings). Create the root admin first at `https://fluxgate.tech/setup`.

| Option | Value |
| --- | --- |
| `HomePageContent` | `https://fluxgate.tech/home.html` |
| `SystemName` | `Fluxgate` |
| `Logo` | `https://fluxgate.tech/brand/logo.svg?v=2` |
| `ServerAddress` | `https://fluxgate.tech` |

The `?v=2` query on `Logo` busts browser caches after a logo change.

Sub2API (fresh stack): follow `deploy/sub2api/RUNBOOK.md`; `ops/gen-env.sh` writes a 0600 `.env` with random secrets. S-old: copy `deploy/sub2api/s-old/.env.example` to `.env` and fill in the values on the server. If `ADMIN_EMAIL` and `ADMIN_PASSWORD` are empty, Sub2API auto-setup creates an admin and prints a one-time password in its container logs.

### TLS certificate on a fresh server

`deploy/nginx/fluxgate` references the Let's Encrypt certificate files, so it cannot be loaded before the certificate exists. For the first issuance, enable a temporary HTTP-only server block for `fluxgate.tech` that serves `/.well-known/acme-challenge/` from `/var/www/html`, then run:

```sh
sudo certbot certonly --webroot -w /var/www/html -d fluxgate.tech --cert-name fluxgate.tech
```

Then install `deploy/nginx/fluxgate`, run `sudo nginx -t`, and reload Nginx. The HTTPS server block includes a `/.well-known/acme-challenge/` location, so later renewals work because Let's Encrypt follows the HTTP-to-HTTPS redirect.

## Server data and recovery

Environment files (`.env`), TLS private keys, databases, account credentials, and customer data stay on the server. Restoring channel settings, pricing, and user configuration requires a separate database backup. On a new server, configure the environment variables, restore the databases, and set up the domain and TLS certificates.

Retain the licenses included with each upstream source tree.
