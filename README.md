# Fluxgate API Gateway

This repository contains the source code and deployment configuration for `fluxgate.tech`. Production runs on an Ubuntu server. Deployments are manual, so pushing a commit to GitHub does not update the live site.

## Repository layout

| Path | Contents |
| --- | --- |
| `web/` | Custom home page, documentation, model catalog, and brand assets. Nginx serves these files from `/var/www/fluxgate/`. |
| `src/new-api/` | Full source from `QuantumNous/new-api` at revision `04dfcbb7128982d78b63a2ecb15f6d20c7305f44`, matching the production image. |
| `src/sub2api/` | Full source from `Wei-Shaw/sub2api` at revision `9494105c7e350937a61bd78b3f913a5a10867f58`, matching the production image. |
| `deploy/new-api/` | Docker Compose configuration for `/home/ubuntu/new-api/`. |
| `deploy/sub2api/` | Docker Compose configuration for `/home/ubuntu/sub2api/`. Use the base file and the override together. |
| `deploy/nginx/` | Site configuration for `/etc/nginx/sites-enabled/fluxgate` and the snippet at `/etc/nginx/snippets/fluxgate-public.conf`. |
| `docs/` | Operations checklist and `DESKTOP-LOGIN.md`, the Fluxgate Agent desktop login contract implemented in `src/new-api` (endpoints, configuration, deployment). |
| `tools/desktop-login-e2e/` | End-to-end test that drives a locally built new-api with the Fluxgate Agent client code. |

## Maintenance

### Publish a static page

Static files can be deployed individually. For example, to update the documentation, run this command from the repository root:

```sh
scp web/docs.html fluxgate:/tmp/fluxgate-docs.html
```

Review the uploaded file, then install it:

```sh
ssh fluxgate 'sudo install -m 644 /tmp/fluxgate-docs.html /var/www/fluxgate/docs.html'
```

After changing the Nginx configuration, run `nginx -t` on the server. Reload Nginx only after the check passes.

### Update an application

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

Sub2API: copy `deploy/sub2api/.env.example` to `.env` and fill in the values on the server. If `ADMIN_EMAIL` and `ADMIN_PASSWORD` are empty, Sub2API auto-setup creates an admin and prints a one-time password in its container logs.

### TLS certificate on a fresh server

`deploy/nginx/fluxgate` references the Let's Encrypt certificate files, so it cannot be loaded before the certificate exists. For the first issuance, enable a temporary HTTP-only server block for `fluxgate.tech` that serves `/.well-known/acme-challenge/` from `/var/www/html`, then run:

```sh
sudo certbot certonly --webroot -w /var/www/html -d fluxgate.tech --cert-name fluxgate.tech
```

Then install `deploy/nginx/fluxgate`, run `sudo nginx -t`, and reload Nginx. The HTTPS server block includes a `/.well-known/acme-challenge/` location, so later renewals work because Let's Encrypt follows the HTTP-to-HTTPS redirect.

## Server data and recovery

Environment files (`.env`), TLS private keys, databases, account credentials, and customer data stay on the server. Restoring channel settings, pricing, and user configuration requires a separate database backup. On a new server, configure the environment variables, restore the databases, and set up the domain and TLS certificates.

Retain the licenses included with each upstream source tree.
