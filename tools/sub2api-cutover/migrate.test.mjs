import test from "node:test";
import assert from "node:assert/strict";
import { buildImportPlan, reconcile } from "./migrate.mjs";

const snapshot = {
  users: [
    { id: 7, email: "Alice@Example.test", username: "alice", role: 1, status: 1, quota: 1000000 },
    { id: 8, email: "disabled@example.test", username: "disabled", role: 1, status: 2 },
  ],
  tokens: [
    { id: 70, user_id: 7, key: "fixture-active-key-not-a-secret", name: "desktop", status: 1, expired_time: -1, remain_quota: 0, unlimited_quota: true },
    { id: 80, user_id: 8, key: "fixture-disabled-key-not-a-secret", name: "personal", status: 2, expired_time: -1 },
    { id: 90, user_id: 7, key: "fixture-exhausted-key-not-a-secret", name: "limited", status: 1, expired_time: -1, remain_quota: 0, unlimited_quota: false },
    { id: 91, user_id: 7, key: "fixture-limited-key-not-a-secret", name: "limited", status: 1, expired_time: -1, remain_quota: 1, unlimited_quota: false },
  ],
};

test("cutover plan is repeatable and keeps legacy key status", () => {
  const first = buildImportPlan(snapshot);
  const second = buildImportPlan(snapshot, first);
  assert.equal(first.users.length, 2);
  assert.equal(first.keys.length, 3);
  assert.equal(first.keys.find((key) => key.source_ref === "new-api:token:70").status, "active");
  assert.equal(first.keys.find((key) => key.source_ref === "new-api:token:80").status, "disabled");
  assert.equal(first.keys.find((key) => key.source_ref === "new-api:token:70").quota_mode, "unlimited");
  assert.equal(first.keys.find((key) => key.source_ref === "new-api:token:90").status, "quota_exhausted");
  assert.deepEqual(first.blocked, [{ source_ref: "new-api:token:91", user_ref: "new-api:user:7", blocked: "source integer quota has no approved USD conversion" }]);
  assert.deepEqual(second.users, []);
  assert.deepEqual(second.keys, []);
  assert.deepEqual(second.skipped.sort(), ["new-api:token:70", "new-api:token:80", "new-api:token:90", "new-api:user:7", "new-api:user:8"]);
});

test("target revocation wins after rollback to an active source snapshot", () => {
  const plan = buildImportPlan(snapshot, { users: [], keys: [], revoked: ["new-api:token:70"] });
  const key = plan.keys.find((item) => item.source_ref === "new-api:token:70");
  assert.equal(key.status, "disabled");
  assert.equal(key.revocation_origin, "target");
});

test("per-user reconciliation detects only references, never key material", () => {
  const plan = buildImportPlan(snapshot);
  const target = { users: [plan.users[0]], keys: [plan.keys[0]] };
  assert.deepEqual(reconcile(plan, target), {
    missing: ["new-api:user:8", "new-api:token:80", "new-api:token:90"],
    changed: [],
    unexpected: [],
  });
});

test("converter fails closed on absent owner", () => {
  assert.throws(() => buildImportPlan({ users: [], tokens: [{ id: 9, user_id: 999, key: "fixture-only" }] }), /owner is absent/);
});
