# Sub2API account/key cutover preflight

`migrate.mjs` converts a restricted, read-only JSON export of the current
`new-api` `users` and `tokens` rows into a deterministic import plan. It is an
offline preflight: it does not contact either database, emit credentials, or
change traffic. Store both input and plan only in the task's restricted F: drive
directory; synthetic fixtures are the sole credentials committed to git.

Run `node tools/sub2api-cutover/cli.mjs <snapshot.json> <restricted-plan.json>
[previous-plan.json]`. The command is deliberately silent on success and writes
the result with owner-only permissions where the filesystem supports them.

The converter preserves the opaque API key value exclusively in the import
plan, so Sub2API can authenticate existing personal and desktop keys. Its
fingerprint hashes the key before reconciliation and no report contains a key.
Run it twice with the first plan as `previousPlan`; unchanged source references
are skipped. Reconcile the target-side importer output with `reconcile()` and
block cutover on any missing, changed, or unexpected reference.

Source-to-target mappings: `users.id` and `tokens.id` become stable
`new-api:<kind>:<id>` references; email, username, active/disabled status, role,
key name, expiry, and IP allowlist are mapped. Deliberately unmapped fields are
password hashes and sessions (different authentication contract), integer user
and token quotas (no approved conversion to Sub2API USD values), and group/model
limits (need an approved target mapping). The source schema is
`src/new-api/model/user.go` and `src/new-api/model/token.go`; target constraints
are `src/sub2api/backend/ent/schema/user.go` and `api_key.go`.

An explicitly unlimited source key becomes `quota_mode: unlimited`; an exhausted
finite key becomes `quota_exhausted`, never unlimited. A finite positive source
quota is placed in `blocked` until a USD conversion is approved. Persist target
revocations as `previousPlan.revoked` source references: a rerun or source-side
rollback cannot reactivate them.

The Sub2API API-key middleware already rejects a disabled key before a request
is handled; the existing focused test is
`src/sub2api/backend/internal/server/middleware/api_key_auth_test.go`.
