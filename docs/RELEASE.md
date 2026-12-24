# Release and rollback runbook

This runbook covers the release and rollback process that exists today. It does not add tooling. Production is deployed by hand over SSH (README, "Maintenance"), so pushing to `main` changes nothing live. This repository has no git tags, no image registry and no changelog, so every release has to be recorded by hand in the release log described below.

Commands marked **local** were run while writing this document (see [Verification log](#verification-log)). Commands marked **server** run on the production host. They are shown for the operator and were not run.

## What gets released

| Component | Built from | Version marker | Deployed through |
| --- | --- | --- | --- |
| new-api (gateway, console, desktop login) | `src/new-api/Dockerfile` (web build with bun, then a Go build) | Image reference in `NEW_API_IMAGE`. The default is the upstream digest in `deploy/new-api/docker-compose.yml`. The binary reports `common.Version` (`src/new-api/common/constants.go:14`), which the Dockerfile sets from `src/new-api/VERSION` (empty in this repo). It is served as `data.version` by `/api/status` (`src/new-api/controller/misc.go:52`) and can be overridden by a `VERSION` env var (`src/new-api/common/init.go:35`). | `/home/ubuntu/new-api/` with `deploy/new-api/docker-compose.yml` and `.env` (`deploy/new-api/.env.example`) |
| sub2api (fresh stack) | Official upstream image only, no local build | `SUB2API_IMAGE` in `deploy/sub2api/.env.example` (tag@digest, currently 0.2.31). Upgrade and rollback: `deploy/sub2api/RUNBOOK.md` | `/opt/fluxgate-sub2api/` with `deploy/sub2api/compose.yml` |
| sub2api (S-old) | `src/sub2api/Dockerfile` (unmodified upstream) | `SUB2API_IMAGE`. The default is the upstream digest in `deploy/sub2api/s-old/docker-compose.yml`. Upstream version: `src/sub2api/backend/cmd/server/VERSION` (0.2.25). | `/home/ubuntu/sub2api/` with the base Compose file and `docker-compose.override.yml` |
| Nginx site | `deploy/nginx/fluxgate`, `deploy/nginx/fluxgate-public.conf` | git commit only | `/etc/nginx/sites-enabled/fluxgate`, `/etc/nginx/snippets/fluxgate-public.conf` |
| Static site | `site/` (React, PR #46; `web/` until it merges) | Build: `cd site && npm ci && npm run typecheck && npm test && npm run build` (Node 24+), output `site/dist/`. | Upload `site/` and `brand/` first, then the HTML, into `/var/www/fluxgate/`; roll back by rebuilding and uploading the previous commit (`docs/SITE-DEPLOY.md`) |
| Fluxgate Agent installer (built in `fluxgate_agent`). **Published separately under `/client/` with `deploy/sub2api-cutover/scripts/publish-client.sh` (owner 2026-12-24, `docs/SITE-DEPLOY.md`). The old addresses stay closed: after the sub2api switch `/download/` and `/downloads/` answer 404 (`deploy/sub2api/RUNBOOK.md` §10).** | `tools/package-win/build.mjs` in that repo, which writes `Fluxgate-Setup-<version>-x64.exe` | `version` in `apps/desktop/package.json` there (0.6.3 on `origin/main`; root `package.json` is 0.6.2) | `/var/www/fluxgate/download/` served by the `location ^~ /download/` block in `deploy/nginx/fluxgate`; `web/home.html` links `/download/Fluxgate-Setup-latest-x64.exe` |

Pinned upstream images, as recorded when the repository was created:

- new-api: `calciumion/new-api@sha256:3015ce453f9a0cc1b4f332e145b5006a813f0b9a03e7c7573fde9a6ae528f015`. Its OCI labels say `version=v1.0.0-rc.52` and `revision=04dfcbb7128982d78b63a2ecb15f6d20c7305f44`, the same revision the README gives for `src/new-api/`.
- sub2api: `weishaw/sub2api@sha256:2fae951d1050f0e0d4d62c1691af9ff919439201f3fec0b5ab7f4aefee83a8fa` (revision `9494105c…` per the README).

Fluxgate's changes to new-api (desktop login, Claude-only keys, rate limits, console changes; `git log -- src/new-api`) exist only in images built from this repository. The upstream digest does **not** contain them. Which image production runs at any time is not recorded in git, which is why the release log matters.

CI (`.github/workflows/`) only checks code. It does not build or publish images. `repo-checks.yml` runs the Node tests and `tools/deploy-check/check.sh`, `new-api.yml` runs the Go and web tests, and `security.yml` runs gitleaks.

## 1. Record the release

### Build a traceable new-api image

A local build has no OCI labels, and `/api/status` reports an empty version because `src/new-api/VERSION` is empty. Put the commit in the tag and in a label:

```sh
# local, from the repository root, on a clean checkout of the commit being released
git status --porcelain            # must print nothing
SHA=$(git rev-parse HEAD)
docker build -t fluxgate/new-api:$(git rev-parse --short=12 HEAD) \
  --label org.opencontainers.image.revision=$SHA \
  --label org.opencontainers.image.source=https://github.com/wyh030410/fluxgate-server \
  src/new-api
docker image inspect fluxgate/new-api:$(git rev-parse --short=12 HEAD) --format '{{.Id}}'
```

Without a registry, the image reaches the server by `docker save | ssh fluxgate docker load` or by building on the server from the same commit. Either way, record the image ID (`sha256:…`), because a tag can be overwritten.

### Read what is running

```sh
# server
cd /home/ubuntu/new-api && docker compose images && grep '^NEW_API_IMAGE=' .env
docker inspect new-api --format '{{.Config.Image}} {{.Image}} {{index .Config.Labels "org.opencontainers.image.revision"}} {{index .Config.Labels "org.opencontainers.image.version"}}'
cd /home/ubuntu/sub2api && docker compose -f docker-compose.yml -f docker-compose.override.yml images
docker inspect sub2api --format '{{.Config.Image}} {{.Image}}'
curl -fsS http://127.0.0.1:3000/api/status | grep -o '"version":"[^"]*"'
```

`{{.Image}}` is the image ID the container really runs, whatever tag `.env` names.

### Release log

Keep one entry per production change in `docs/release-log.md` (template in that file), newest first. An entry records:

- **date / operator / what changed**: new-api, sub2api, nginx, web, installer
- **server repo commit**: `git rev-parse HEAD` of the checkout that was deployed
- **new-api**: the `NEW_API_IMAGE` value, the image ID from `docker inspect`, and `/api/status` `version`
- **sub2api**: the `SUB2API_IMAGE` value and image ID
- **agent**: the installer file name, its `shasum -a 256`, and the `fluxgate_agent` commit it was built from
- **contract**: the result of the contract checks below against both commits
- **DB**: whether a backup was taken (file name and location on the server) and which migrations or new tables are expected
- **previous (rollback target)**: the values of the entry this one replaces
- **verification**: which checks in section 2 passed

## 2. Verify a release

Before deploying, on the commit being released (all **local**):

```sh
node --test 'tools/**/*.test.mjs'     # desktop contract vs docs, web/ syntax and assets
sh tools/deploy-check/check.sh        # docker compose config -q for both projects, nginx -t
```

Check the agent/server contract in both directions. `fluxgate_agent` keeps the manifest `contracts/desktop-api.json` (`"version": 1`), and this repository keeps `docs/DESKTOP-LOGIN.md`:

```sh
# server side: also prints client paths and reasons the server does not serve
FLUXGATE_AGENT_DIR=<fluxgate_agent checkout> node --test tools/contract-check/
# add CONTRACT_STRICT_AGENT=1 to turn that report into a failure

# agent side, run with the agent's script; reads this repo through git show, no checkout
node <fluxgate_agent>/tools/contract/check-desktop-contract.mjs --server <this repo> --ref <commit being released>
```

Endpoints listed as `pending` in the manifest (billing fallback, subscriptions, usage) are expected to return 404. The agent tolerates that. Any other mismatch blocks the release.

After deploying (**server**):

```sh
cd /home/ubuntu/new-api && docker compose ps            # new-api should be "healthy"; its healthcheck greps /api/status for "success"
cd /home/ubuntu/sub2api && docker compose -f docker-compose.yml -f docker-compose.override.yml ps   # healthcheck: GET :8080/health
curl -fsS http://127.0.0.1:8080/health
docker logs --since 10m new-api 2>&1 | grep -iE 'error|panic|migrat' | tail -n 50
sudo nginx -t
```

From outside (any machine):

```sh
curl -fsS https://fluxgate.tech/api/status | grep -o '"success":true'
curl -s https://fluxgate.tech/api/v1/desktop/me   # Fluxgate build: 401 with "reason":"DESKTOP_TOKEN_MISSING"; upstream image: 404 "Invalid URL"
curl -fsSI https://fluxgate.tech/download/Fluxgate-Setup-latest-x64.exe | grep -iE '^(HTTP|content-length|content-disposition)'   # old new-api site only; after the sub2api switch: 404
```

Then sign in once from the desktop client and once in the web console. The manual checks in `docs/OPS-CHECKLIST.md` ("发布前复核") still apply. Record what passed in the release log.

## 3. Last known good version and rollback

**Finding the target.** Use the "previous" values of the latest release log entry. Without a log, the fallbacks are:

- new-api / sub2api: the image IDs still on the server (`docker image ls --digests calciumion/new-api`, `docker image ls fluxgate/new-api`) and the default digests in the Compose files, which are the original production images.
- Server repo: `git log --oneline` (there are no tags). Deployed config should match a commit on `main`.
- Installer: only what is still in `/var/www/fluxgate/download/` (old new-api site only; after the sub2api switch nothing there is served).

Do not delete the previous image from the server (`docker image prune -a`) until the next release is confirmed good. Without a registry, that local copy is the rollback.

### new-api

```sh
# server
cd /home/ubuntu/new-api
cp .env .env.bak-$(date -u +%Y%m%dT%H%M%SZ)
# set NEW_API_IMAGE=<previous image reference> in .env (leave it empty to use the Compose default digest)
docker compose config --images | grep new-api   # must show the rollback target
docker compose up -d new-api
docker inspect new-api --format '{{.Image}}'    # compare with the release log
```

Database caveats:

- new-api migrates with GORM `AutoMigrate` at startup (`src/new-api/model/main.go:325`). It adds tables and columns and never removes them. An older image usually starts on a newer schema. A rollback does not undo data the newer version wrote.
- Desktop login adds `desktop_auth_codes`, `desktop_sessions` and `desktop_keys` (`docs/DESKTOP-LOGIN.md`, "Database migration"). Rolling back to an image without desktop login leaves them unused, and desktop keys stay as ordinary rows in `tokens`, so they still work as relay keys. Desktop sign-in fails until the feature is redeployed: `/api/v1/desktop/*` returns 404, and `/oauth/desktop/authorize` falls through to the SPA (HTTP 200, but no consent page).
- Take a PostgreSQL backup before every image change, because the repository has no backup tooling. For example, with the Compose service names here (**server**): `docker compose exec -T postgres pg_dump -U root -Fc new-api > ~/backups/new-api-$(date -u +%Y%m%dT%H%M%SZ).dump`. Restoring a dump is the only way to undo a schema or data change.

### sub2api

Same steps in `/home/ubuntu/sub2api` with `SUB2API_IMAGE`, always passing both Compose files. sub2api runs numbered SQL migrations (`src/sub2api/backend/migrations/`, applied by `backend/internal/repository/migrations_runner.go` and tracked in `schema_migrations`). They have no down migrations. If the newer image applied migrations, an older image may not run against that schema, and the only safe rollback is image plus a database restore. Back up `sub2api-postgres` first. Keep PostgreSQL on major version 17 (override file). Changing the major version needs a dump and restore, not a rollback.

### Nginx and the static site

Check out the last good commit's file, upload it, and validate it before reloading. A failed `nginx -t` leaves the running config in place.

```sh
git show <good-commit>:deploy/nginx/fluxgate > /tmp/fluxgate.nginx        # local
scp /tmp/fluxgate.nginx fluxgate:/tmp/fluxgate.nginx
ssh fluxgate 'sudo cp /etc/nginx/sites-enabled/fluxgate /tmp/fluxgate.nginx.bak && sudo install -m 644 /tmp/fluxgate.nginx /etc/nginx/sites-enabled/fluxgate && sudo nginx -t && sudo systemctl reload nginx'
```

`web/` files are restored the same way, with `git show <good-commit>:web/<file>` and the `scp` + `install` steps in the README.

### Agent installer

Old new-api site only. After the sub2api switch the new client is under `/client/` (`docs/SITE-DEPLOY.md`), and `/download/` is a 404 whatever is on disk (owner 2026-12-23, `deploy/sub2api/RUNBOOK.md` §10).

`/download/Fluxgate-Setup-latest-x64.exe` is a fixed name. Keep each versioned file `Fluxgate-Setup-<version>-x64.exe` next to it, and roll back by copying the previous versioned file over `latest`. Also restore the version text in `web/home.html` if it changed. Nginx sends `Cache-Control: max-age=300`, so expect up to 5 minutes of stale downloads.

This only affects new downloads. Installed clients keep their version. The agent's auto-updater (`apps/desktop/src/updater.ts` in `fluxgate_agent`) refuses a feed whose version is lower than the last verified one ("downgrade"), so a broken client release is fixed by shipping a higher version, not by republishing an old feed. No update feed is served from this repository.

### Compatibility between the agent and the server

There is no protocol version negotiation. The only compatibility record is the manifest (`contracts/desktop-api.json` in `fluxgate_agent`) plus the two contract checks in section 2. Before rolling the server back, run the contract checks with `--ref <rollback commit>` against the agent version users have. Installed clients cannot be rolled back. If the rollback target lacks an endpoint those clients call as `implemented`, the rollback breaks them.

## 4. Rehearse a rollback

### Static check (no test environment)

All **local**, from the repository root:

```sh
sh tools/deploy-check/check.sh

# the rollback target exists in the registry and has the expected revision
docker buildx imagetools inspect calciumion/new-api@sha256:3015ce453f9a0cc1b4f332e145b5006a813f0b9a03e7c7573fde9a6ae528f015
docker buildx imagetools inspect calciumion/new-api@sha256:3015ce453f9a0cc1b4f332e145b5006a813f0b9a03e7c7573fde9a6ae528f015 \
  --format '{{json .Image}}' | grep -o '"org.opencontainers.image.revision":"[^"]*"'
docker buildx imagetools inspect weishaw/sub2api@sha256:2fae951d1050f0e0d4d62c1691af9ff919439201f3fec0b5ab7f4aefee83a8fa

# Compose resolves the override to the image you expect
(cd deploy/new-api && PG_PASSWORD=x REDIS_PASSWORD=x SESSION_SECRET=x \
  NEW_API_IMAGE=<rollback image> docker compose --env-file /dev/null config --images)
(cd deploy/sub2api/s-old && POSTGRES_PASSWORD=x SUB2API_IMAGE=<rollback image> \
  docker compose --env-file /dev/null -f docker-compose.yml -f docker-compose.override.yml config --images)

# the old deploy/ (Compose files and nginx config) still passes the same checks;
# <good-commit> must contain tools/deploy-check (0c3fe23 or later)
D=$(mktemp -d) && git archive <good-commit> deploy tools/deploy-check | tar -x -C "$D" \
  && sh "$D/tools/deploy-check/check.sh"; rm -rf "$D"
git diff <good-commit> HEAD -- deploy/        # what the rollback changes
```

For a locally built image (no registry), check on the server that the rollback target is still present: `docker image inspect <image ID> --format '{{.Id}}'` (**server**).

### Local rehearsal (Docker on a workstation)

This rehearsal upgrades the original upstream image to a Fluxgate build and back on a throwaway database. It uses the production Compose file unchanged, in a scratch directory with a separate project name and dummy secrets. The Compose file sets fixed `container_name`s (`new-api`, `redis`, `postgres`) and binds `127.0.0.1:3000`, so nothing else may use those names or that port.

```sh
R=$(mktemp -d) && cp deploy/new-api/docker-compose.yml "$R"/
UP=calciumion/new-api@sha256:3015ce453f9a0cc1b4f332e145b5006a813f0b9a03e7c7573fde9a6ae528f015
NEW=fluxgate/new-api:$(git rev-parse --short=12 HEAD)          # built as in section 1
cd "$R"
printf 'PG_PASSWORD=rehearsal\nREDIS_PASSWORD=rehearsal\nSESSION_SECRET=rehearsal\n' > .env
status() { until curl -fsS http://127.0.0.1:3000/api/status >/dev/null 2>&1; do sleep 2; done
           curl -fsS http://127.0.0.1:3000/api/status | grep -o '"version":"[^"]*"'
           curl -s -w ' %{http_code}\n' http://127.0.0.1:3000/api/v1/desktop/me | grep -oE '"reason":"[A-Z_]+"|Invalid URL|[0-9]{3}$' | tr '\n' ' '; echo; }
tables() { docker compose -p fluxgate-rehearsal exec -T postgres psql -U root -d new-api -Atc "select string_agg(tablename, ',') from pg_tables where tablename like 'desktop_%'"; }

NEW_API_IMAGE=$UP  docker compose -p fluxgate-rehearsal up -d && status && tables   # 1. old release
NEW_API_IMAGE=$NEW docker compose -p fluxgate-rehearsal up -d new-api && status && tables   # 2. upgrade: desktop tables appear
NEW_API_IMAGE=$UP  docker compose -p fluxgate-rehearsal up -d new-api && status && tables   # 3. rollback: old image starts on the newer schema
docker compose -p fluxgate-rehearsal down -v && rm -rf "$R"                          # clean up, including the volume
```

Expected results: step 1 reports `v1.0.0-rc.52`, `Invalid URL 404` and no `desktop_*` tables. Step 2 reports an empty version (see Gaps), `"reason":"DESKTOP_TOKEN_MISSING" 401`, and the three `desktop_*` tables. Step 3 reports `v1.0.0-rc.52` and `Invalid URL 404` again. The tables remain but are unused, and the container becomes healthy on the newer schema. Do not use the status code of `/oauth/desktop/authorize` to tell builds apart: the upstream SPA answers it with 200. The [Verification log](#verification-log) has the results from this run. To rehearse a rollback with real data, restore a copy of a production dump into the rehearsal database first. Never point the rehearsal at production.

## 5. Gaps

These are missing for a real release process. None of them are fixed by this document:

- **No git tags or releases.** Nothing marks which commit is in production. Tag on deploy (for example `server-YYYYMMDD-N`) or keep the release log as the source of truth.
- **No registry or image build in CI.** Fluxgate new-api images are built by hand and exist only on the machine that built them. A lost server means a rebuild, and rebuilds are not guaranteed to be byte-identical. A private registry plus a CI build job that pushes by digest would make rollback targets durable.
- **Empty `src/new-api/VERSION`.** Fluxgate builds report an empty version in `/api/status` and the console. Writing the commit into `VERSION` at build time, or setting `VERSION` in the Compose environment, would fix this but changes build or deploy config.
- **No signing or provenance.** Images are not signed, and there is no SBOM or attestation. The Windows installer is unsigned (`web/home.html` tells users to click through SmartScreen). The agent updater supports signed feeds, but no feed or signing key is set up from this repository.
- **No changelog** in either repository, and no release notes for users.
- **No protocol version.** `contracts/desktop-api.json` has `"version": 1`, but the server does not expose a contract version and the client does not send one (`app_version` is only passed to the authorize page as metadata). Compatibility is checked only by the contract scripts at release time.
- **No backup or restore tooling.** There is no scripted PostgreSQL backup or restore drill, no down migrations for sub2api, and AutoMigrate cannot undo schema changes in new-api.
- **No staging environment.** The local rehearsal above is the only rehearsal, and it does not run sub2api, nginx or TLS.
- **Installer versions are not retained by policy.** `latest` is a fixed file name, and keeping old versioned installers on the server is manual.
- **Server drift.** `deploy/nginx/fluxgate` contains blocks marked "added on server". There is no check that the server's files match the repository. A `diff` against `git show main:…` on each release would catch drift.

## Verification log

Run on 2026-12-08 on macOS arm64 with Docker 29.10.1 and Node 26.13.1, against commit `f92c7e5` and `fluxgate_agent` `origin/main` `bfe2cfa` (extracted with `git archive` into a scratch directory; the agent checkout was not modified).

| Command | Result |
| --- | --- |
| `node --test 'tools/**/*.test.mjs'` | 8 pass, 0 fail, 2 skipped (e2e needs `NEW_API_BIN`; drift report needs `FLUXGATE_AGENT_DIR`) |
| `FLUXGATE_AGENT_DIR=<agent> node --test tools/contract-check/` | 6 pass, 0 fail |
| `node <agent>/tools/contract/check-desktop-contract.mjs --server . --ref HEAD` | `desktop contract: ok`; 6 agent endpoints pending on the server (billing fallback, subscriptions, usage), as expected |
| `sh tools/deploy-check/check.sh` | `deploy config OK` (both Compose projects, missing-password failure, `nginx -t` in `nginx:1.27-alpine`) |
| `docker buildx imagetools inspect` on both pinned digests | both resolve (multi-arch index, amd64 and arm64). new-api labels: `v1.0.0-rc.52`, revision `04dfcbb7…` |
| `docker compose … config --images` with `NEW_API_IMAGE` set, and for sub2api with both files | prints the expected image references |
| `docker build --check src/new-api` | no warnings |
| `docker build` of `src/new-api` with the revision label from section 1 (tagged `fluxgate/new-api:rehearsal-<short sha>`) | built. `docker inspect` shows the revision label `f92c7e53…` |
| Local rehearsal, step 1 (upstream digest) | `/api/status` `success: true`, `version: v1.0.0-rc.52`. `/api/v1/desktop/me` returns `Invalid URL 404`. No `desktop_*` tables. `docker inspect` shows the pinned digest and revision label |
| Local rehearsal, step 2 (Fluxgate build) | `version: ""` (empty `VERSION`), `DESKTOP_TOKEN_MISSING 401`, tables `desktop_auth_codes, desktop_keys, desktop_sessions` created |
| Local rehearsal, step 3 (rollback to the upstream digest) | `version: v1.0.0-rc.52`, `Invalid URL 404`, the three tables still present, container `healthy`. `down -v` removed the containers, network and volume |
| Old-commit static check: `git archive 0c3fe23 deploy tools/deploy-check \| tar -x` + `check.sh` | `deploy config OK` |

Server commands (marked **server**) and requests to `fluxgate.tech` were not run.
