// Converts a deliberately small, read-only export of new-api users and tokens
// into a Sub2API import plan. It never opens a database and never writes keys
// to stdout; operators must store the resulting plan in their restricted F:
// cutover directory and hand it to the target-side importer over a protected
// channel.
import { createHash } from "node:crypto";

const active = 1;

function fingerprint(value) {
  return createHash("sha256").update(JSON.stringify(value)).digest("hex");
}

function requiredString(value, field, sourceRef) {
  if (typeof value !== "string" || value.trim() === "") {
    throw new Error(`${sourceRef}: ${field} is required`);
  }
  return value.trim();
}

function sourceRef(kind, id) {
  if (!Number.isSafeInteger(id) || id <= 0) throw new Error(`${kind} id must be a positive integer`);
  return `new-api:${kind}:${id}`;
}

function targetUser(source) {
  const ref = sourceRef("user", source.id);
  const email = requiredString(source.email, "email", ref).toLowerCase();
  // Password hashes are deliberately not migrated. The target has a different
  // login/session contract, so importing one would make a password claim we
  // cannot verify. API keys remain the compatibility credential in this phase.
  return {
    source_ref: ref,
    email,
    username: String(source.username ?? "").trim(),
    status: source.status === active ? "active" : "disabled",
    role: source.role === 10 || source.role === 100 ? "admin" : "user",
  };
}

function targetKey(source, userRef, revoked) {
  const ref = sourceRef("token", source.id);
  const key = requiredString(source.key, "key", ref);
  const expiresAt = source.expired_time === -1 || source.expired_time === 0
    ? null
    : new Date(source.expired_time * 1000).toISOString();
  const sourceExhausted = source.status === 4 || (source.status === active && source.unlimited_quota === false && source.remain_quota <= 0);
  const sourceLimited = source.status === active && source.unlimited_quota === false && source.remain_quota > 0;
  if (sourceLimited) {
    return { source_ref: ref, user_ref: userRef, blocked: "source integer quota has no approved USD conversion" };
  }
  return {
    source_ref: ref,
    user_ref: userRef,
    // This is intentionally present only in the restricted import plan. Never
    // include it in reports, errors, stdout, or reconciliation output.
    key,
    name: String(source.name ?? "legacy key").trim() || "legacy key",
    status: revoked ? "disabled" : sourceExhausted ? "quota_exhausted" : source.status === active ? "active" : "disabled",
    quota_mode: source.status === active && source.unlimited_quota === true ? "unlimited" : sourceExhausted ? "exhausted" : "not_migrated",
    ...(revoked ? { revocation_origin: "target" } : {}),
    expires_at: expiresAt,
    ip_whitelist: String(source.allow_ips ?? "").split(/[\n,]/).map((v) => v.trim()).filter(Boolean),
  };
}

export function buildImportPlan(snapshot, previousPlan = { users: [], keys: [] }) {
  if (!snapshot || !Array.isArray(snapshot.users) || !Array.isArray(snapshot.tokens)) {
    throw new Error("snapshot must contain users and tokens arrays");
  }
  const previous = new Map([...previousPlan.users, ...previousPlan.keys].map((record) => [record.source_ref, record.fingerprint]));
  const revoked = new Set(previousPlan.revoked ?? []);
  const users = [];
  const keys = [];
  const blocked = [];
  const skipped = [];
  const userRefs = new Map();

  for (const source of snapshot.users) {
    const converted = targetUser(source);
    const semantic = { ...converted };
    const record = { ...converted, fingerprint: fingerprint(semantic) };
    userRefs.set(source.id, record.source_ref);
    if (previous.get(record.source_ref) === record.fingerprint) skipped.push(record.source_ref);
    else users.push(record);
  }
  for (const source of snapshot.tokens) {
    const userRef = userRefs.get(source.user_id);
    if (!userRef) throw new Error(`${sourceRef("token", source.id)}: owner is absent from snapshot`);
    const converted = targetKey(source, userRef, revoked.has(sourceRef("token", source.id)));
    if (converted.blocked) {
      blocked.push(converted);
      continue;
    }
    const semantic = { ...converted, key: fingerprint(converted.key) };
    const record = { ...converted, fingerprint: fingerprint(semantic) };
    if (previous.get(record.source_ref) === record.fingerprint) skipped.push(record.source_ref);
    else keys.push(record);
  }
  return { version: 1, users, keys, blocked, skipped, unmapped: [
    "users.password: target authentication/session contract differs; require target password reset or SSO binding",
    "users.quota and tokens.remain_quota/used_quota: source integer quota unit has no verified USD conversion; do not infer balances or key limits",
    "tokens.group and model limits: source names require an approved target group/model mapping",
  ] };
}

export function reconcile(plan, target) {
  const expected = new Map([...plan.users, ...plan.keys].map((record) => [record.source_ref, record.fingerprint]));
  const actual = new Map([...target.users, ...target.keys].map((record) => [record.source_ref, record.fingerprint]));
  return {
    missing: [...expected.keys()].filter((ref) => !actual.has(ref)),
    changed: [...expected].filter(([ref, hash]) => actual.has(ref) && actual.get(ref) !== hash).map(([ref]) => ref),
    unexpected: [...actual.keys()].filter((ref) => !expected.has(ref)),
  };
}
