# Isolated N3 reverse replay

This tool is for a disposable, isolated target only. It does not contact a
production source and it never prints key material. Build from the pinned
candidate:

```sh
cd src/sub2api/backend
go build -o cutover-replay ./cmd/cutover-replay
export CUTOVER_TARGET_DSN='postgresql://cutover:REDACTED@127.0.0.1:5432/cutover?sslmode=require'
```

`CUTOVER_TARGET_DSN` and `CUTOVER_SOURCE_DSN` are required for `reconcile`;
both must be distinct least-privilege PostgreSQL roles with SELECT only on the
cutover N3 tables. Pass values through a protected environment mechanism, not shell history. Before
replay, call `cutover.PrepareReverseReplay` from the isolated preparation tool
to create the cutover-only tables and insert a frozen writer row. Normal server
startup never creates these tables.

The restricted JSON input for reverse replay is an array of objects with
`source_instance`, `event_id`, `account_id`, `key_ref`, `kind`, and, for a
`tighten`, `quota` and `groups` fields. `event_id` is unique per source and
the command is safe to rerun. Example output is deliberately identifier-only:

```text
reverse_replay_events=2
reconcile_differences=0
```

Run `./cutover-replay reverse-replay restricted-events.json` and then
`./cutover-replay reconcile source-instance-name`. The latter reads source and
target independently; it does not accept a plan as source evidence. A mismatch
prints only `account`, `field`, and `reason` and exits 1. An unsupported event,
missing target key, ownership mismatch, or a quota increase exits 1 and rolls
the transaction back; the writer handoff remains frozen. There is no
`rollback.sh` integration: deployment rollback scripts must not unfreeze or
mark `handed_off`; release must reconcile again before any writer change.

Current scope reconciles stable key ownership, quota, group and revocation.
It does **not** yet independently model user group/concurrency/RPM/subscription,
key expiry/model policy, or a source-side reader. Treat those absent fields as
an N3 gate failure, not equivalence.
