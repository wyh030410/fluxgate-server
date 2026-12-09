## What and why

## How it was tested

<!-- Paste the commands you ran and their results. CI runs the same checks:
node --test 'tools/**/*.test.mjs' · sh tools/deploy-check/check.sh ·
new-api: go vet / make test / bun check -b / bun run test -->

## Checklist

- [ ] Desktop routes or error reasons changed → `docs/DESKTOP-LOGIN.md` updated (the contract check enforces this)
- [ ] Desktop contract changed → matching change or issue in `fluxgate_agent`
- [ ] New environment variables → documented, and added to `deploy/*/docker-compose.yml` / `.env.example` if production needs them
- [ ] Database change → migration and rollback described
- [ ] Deployment steps, if any, described (pushing to `main` does not deploy)
