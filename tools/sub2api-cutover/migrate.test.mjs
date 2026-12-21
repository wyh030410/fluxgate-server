import test from "node:test";
import assert from "node:assert/strict";
import { buildImportPlan, reconcile } from "./migrate.mjs";

const snapshot = {
  users: [
    { id: 7, email: "Alice@Example.test", username: "alice", role: 1, status: 1, quota: 1000000 },
    { id: 8, email: "disabled@example.test", username: "disabled", role: 1, status: 2 },
  ],
  tokens: [
    { id: 70, user_id: 7, key: "fixture-active-key-not-a-secret", name: "desktop", status: 1, expired_time: -1, remain_quota: 1 },
    { id: 80, user_id: 8, key: "fixture-disabled-key-not-a-secret", name: "personal", status: 2, expired_time: -1 },
  ],
};

test("cutover plan is repeatable and keeps legacy key status", () => {
  const first = buildImportPlan(snapshot);
  const second = buildImportPlan(snapshot, first);
  assert.equal(first.users.length, 2);
  assert.equal(first.keys.length, 2);
  assert.equal(first.keys.find((key) => key.source_ref === "new-api:token:70").status, "active");
  assert.equal(first.keys.find((key) => key.source_ref === "new-api:token:80").status, "disabled");
  assert.deepEqual(second.users, []);
  assert.deepEqual(second.keys, []);
  assert.deepEqual(second.skipped.sort(), ["new-api:token:70", "new-api:token:80", "new-api:user:7", "new-api:user:8"]);
});

test("per-user reconciliation detects only references, never key material", () => {
  const plan = buildImportPlan(snapshot);
  const target = { users: [plan.users[0]], keys: [plan.keys[0]] };
  assert.deepEqual(reconcile(plan, target), {
    missing: ["new-api:user:8", "new-api:token:80"],
    changed: [],
    unexpected: [],
  });
});

test("converter fails closed on absent owner", () => {
  assert.throws(() => buildImportPlan({ users: [], tokens: [{ id: 9, user_id: 999, key: "fixture-only" }] }), /owner is absent/);
});
