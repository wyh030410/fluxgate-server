// End-to-end check of the desktop login contract against a real new-api
// binary (SQLite, random port), driven by the Fluxgate Agent's own
// integration module (a fluxgate_agent checkout, read-only).
//
// It mirrors fluxgate_agent/apps/backend/test/login-flow.test.mjs, replacing
// the mock gateway with the real server and the human approve click with the
// consent page's two requests (session refresh + decision).
//
// Usage (from any directory):
//   NEW_API_BIN=<path to a built new-api binary> \
//   FLUXGATE_AGENT_DIR=<fluxgate_agent checkout with node_modules> \
//   node --test tools/desktop-login-e2e/real-gateway.test.mjs
//
// Optional:
//   E2E_SQL_DSN        run against MySQL/PostgreSQL instead of a temp SQLite
//                      file (use a fresh, empty database).
//   E2E_PRESTART_BINS  comma-separated new-api binaries started (until ready)
//                      and stopped on the same database before the test, e.g.
//                      the previous release then this build, to exercise the
//                      upgrade path and a repeated migration.
import test from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { createServer } from "node:net";
import { mkdtemp, rm } from "node:fs/promises";
import { existsSync } from "node:fs";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { randomBytes } from "node:crypto";

const BIN = process.env.NEW_API_BIN || "";
const AGENT = process.env.FLUXGATE_AGENT_DIR || "";
const BACKEND = path.join(AGENT, "apps/backend");
// Skip (not fail) when the inputs are missing, so `node --test tools/` stays
// usable on machines without a new-api build or a fluxgate_agent checkout.
const missing = [
  !BIN || !existsSync(BIN) ? `NEW_API_BIN (${BIN || "unset"})` : null,
  !AGENT || !existsSync(path.join(BACKEND, "test/integration-entry.ts")) ? `FLUXGATE_AGENT_DIR (${AGENT || "unset"})` : null
].filter(Boolean);
const SKIP = missing.length ? `missing ${missing.join(", ")}; see docs/DESKTOP-LOGIN.md#test` : false;

// The configured catalog deliberately still lists media and OpenAI entries:
// the gateway offers only Claude desktop keys and must strip them.
const catalog = {
  version: "e2e-1",
  enabled: true,
  platform_text_enabled: true,
  image: [{ id: "image-a", label: "Image A" }],
  video: [{ id: "video-a", label: "Video A" }],
  platform_text: [
    { id: "claude-a", protocol: "anthropic", client_kind: "studio_claude", model: "claude-a" },
    { id: "openai-a", protocol: "openai", client_kind: "studio_openai", model: "openai-a" }
  ]
};

async function freePort() {
  return new Promise((resolve, reject) => {
    const srv = createServer();
    srv.once("error", reject);
    srv.listen(0, "127.0.0.1", () => {
      const { port } = srv.address();
      srv.close(() => resolve(port));
    });
  });
}

class Jar {
  cookies = new Map();
  absorb(res) {
    for (const line of res.headers.getSetCookie?.() ?? []) {
      const [pair] = line.split(";");
      const idx = pair.indexOf("=");
      const name = pair.slice(0, idx).trim();
      const value = pair.slice(idx + 1).trim();
      if (value === "" || /max-age=0/i.test(line)) this.cookies.delete(name);
      else this.cookies.set(name, value);
    }
  }
  header() {
    return [...this.cookies].map(([k, v]) => `${k}=${v}`).join("; ");
  }
}

async function startGateway(workdir, bin = BIN) {
  const port = await freePort();
  const base = `http://127.0.0.1:${port}`;
  const child = spawn(bin, ["--port", String(port), "--log-dir", path.join(workdir, "logs")], {
    cwd: workdir,
    env: {
      ...process.env,
      PORT: String(port),
      SQLITE_PATH: path.join(workdir, "e2e.db"),
      SQL_DSN: process.env.E2E_SQL_DSN || "",
      REDIS_CONN_STRING: "",
      SESSION_SECRET: randomBytes(24).toString("hex"),
      CRYPTO_SECRET: randomBytes(24).toString("hex"),
      GIN_MODE: "release",
      DESKTOP_STUDIO_CATALOG: JSON.stringify(catalog),
      DESKTOP_KEY_RATE_LIMIT: "100"
    },
    stdio: ["ignore", "pipe", "pipe"]
  });
  let output = "";
  child.stdout.on("data", (d) => (output += d));
  child.stderr.on("data", (d) => (output += d));
  for (let i = 0; i < 150; i++) {
    if (child.exitCode !== null) throw new Error(`new-api exited early:\n${output.slice(-4000)}`);
    try {
      const r = await fetch(`${base}/api/status`);
      if (r.ok) return { base, child, output: () => output };
    } catch {}
    await new Promise((r) => setTimeout(r, 200));
  }
  child.kill();
  throw new Error(`new-api did not become ready:\n${output.slice(-4000)}`);
}

async function json(res) {
  const text = await res.text();
  try {
    return JSON.parse(text);
  } catch {
    return { raw: text };
  }
}

test("real new-api: desktop login, refresh, keys, logout via the Fluxgate Agent client", { timeout: 120_000, skip: SKIP }, async () => {
  const workdir = await mkdtemp(path.join(tmpdir(), "fluxgate-desktop-e2e-"));
  for (const bin of (process.env.E2E_PRESTART_BINS || "").split(",").filter(Boolean)) {
    const pre = await startGateway(workdir, bin);
    pre.child.kill();
    await new Promise((res) => pre.child.once("exit", res));
  }
  const gateway = await startGateway(workdir);
  const prior = { site: process.env.FLUXGATE_SITE_ORIGIN, sqlite: process.env.SQLITE_PATH, cwd: process.cwd() };
  let integration;
  try {
    const { base } = gateway;
    const api = async (method, p, { body, bearer, jar, headers = {} } = {}) => {
      const res = await fetch(`${base}${p}`, {
        method,
        redirect: "manual",
        headers: {
          ...(body !== undefined ? { "Content-Type": "application/json" } : {}),
          ...(bearer ? { Authorization: `Bearer ${bearer}` } : {}),
          ...(jar ? { Cookie: jar.header() } : {}),
          ...headers
        },
        body: body !== undefined ? JSON.stringify(body) : undefined
      });
      jar?.absorb(res);
      return res;
    };

    // 1. Bootstrap the site: root account, then an ordinary test user with quota.
    let r = await api("POST", "/api/setup", { body: { username: "root", password: "RootPass!2026", confirmPassword: "RootPass!2026" } });
    assert.equal((await json(r)).success, true, "setup");
    const rootJar = new Jar();
    r = await api("POST", "/api/user/login", { body: { username: "root", password: "RootPass!2026" }, jar: rootJar });
    const rootLogin = await json(r);
    assert.equal(rootLogin.success, true, JSON.stringify(rootLogin));
    const rootToken = rootLogin.data.access_token;
    r = await api("POST", "/api/user/", { bearer: rootToken, body: { username: "deskuser", password: "DeskPass!2026", display_name: "Desk User", role: 1 } });
    assert.equal((await json(r)).success, true, "create test user");
    r = await api("GET", "/api/user/search?keyword=deskuser", { bearer: rootToken });
    const found = await json(r);
    const items = found.data?.items ?? found.data ?? [];
    const deskUser = items.find((u) => u.username === "deskuser");
    assert.ok(deskUser, JSON.stringify(found).slice(0, 500));

    // 2. Start the desktop client's login exactly as the app does.
    process.env.FLUXGATE_SITE_ORIGIN = base;
    process.env.SQLITE_PATH = ":memory:";
    process.chdir(BACKEND);
    const require = createRequire(path.join(BACKEND, "package.json"));
    const { build } = require("esbuild");
    const outfile = path.join(workdir, "integration.mjs");
    await build({ entryPoints: [path.join(BACKEND, "test/integration-entry.ts")], bundle: true, platform: "node", format: "esm", outfile, target: "node20", nodePaths: [path.join(BACKEND, "node_modules"), path.join(AGENT, "node_modules")], plugins: [{
      // The bundle lives in a temp dir: point the native/runtime externals at
      // the agent's installed copies.
      name: "agent-externals",
      setup(b) {
        b.onResolve({ filter: /^(better-sqlite3|dotenv)$/ }, (args) => ({ path: pathToFileURL(require.resolve(args.path)).href, external: true }));
      }
    }] });
    integration = await import(`${pathToFileURL(outfile).href}?${Date.now()}`);

    const login = await integration.startLogin();
    const authorizeUrl = new URL(login.authorize_url);
    assert.equal(authorizeUrl.origin, base);
    assert.equal(authorizeUrl.pathname, "/oauth/desktop/authorize");

    // 3. The browser: open the consent page signed out -> the page script sends
    //    the user to /login; sign in there; reopen the consent page.
    const browser = new Jar();
    r = await api("GET", authorizeUrl.pathname + authorizeUrl.search, { jar: browser });
    assert.equal(r.status, 200);
    const page = await r.text();
    assert.match(page, /\/login\?redirect=/);
    assert.match(r.headers.get("content-security-policy") ?? "", /frame-ancestors 'none'/);
    r = await api("POST", "/api/user/auth/refresh", { jar: browser, headers: { Origin: base } });
    assert.equal(r.status, 401, "signed out: refresh fails, so the page redirects to /login");

    // /login must be served in place (the desktop window blocks /sign-in).
    r = await api("GET", "/login?redirect=" + encodeURIComponent(authorizeUrl.pathname + authorizeUrl.search), { jar: browser });
    assert.equal(r.status, 200);
    assert.match(r.headers.get("content-type") ?? "", /text\/html/);
    await r.text();
    r = await api("POST", "/api/user/login", { body: { username: "deskuser", password: "DeskPass!2026" }, jar: browser });
    assert.equal((await json(r)).success, true, "web login");

    // Zero-quota user: consent works but key issuance answers 409 later.
    // 4. Consent page script: refresh the web session, then approve.
    r = await api("POST", "/api/user/auth/refresh", { jar: browser, headers: { Origin: base } });
    const refreshed = await json(r);
    assert.equal(r.status, 200, JSON.stringify(refreshed));
    const webAccess = refreshed.data.access_token;
    const q = Object.fromEntries(authorizeUrl.searchParams);
    r = await api("POST", "/api/v1/desktop/authorize", { bearer: webAccess, jar: browser, body: { ...q, decision: "approve" } });
    const decision = await json(r);
    assert.equal(r.status, 200, JSON.stringify(decision));
    const callback = new URL(decision.data.redirect_url);
    assert.equal(callback.origin, new URL(q.redirect_uri).origin);
    assert.equal(callback.searchParams.get("state"), login.state);

    // 5. The browser follows the redirect to the app's loopback callback; the
    //    app exchanges the code, calls /me, the catalog and keys/ensure.
    r = await fetch(callback);
    assert.equal(r.status, 200);
    assert.equal(integration.pollLogin(login.state).status, "done", JSON.stringify(integration.pollLogin(login.state)));
    const status = integration.getFluxgateStatus();
    assert.equal(status.logged_in, true);
    assert.equal(status.account.username, "deskuser");
    assert.match(status.account.email_masked ?? "", /^$|\*\*\*@/);
    assert.deepEqual(status.key_issues, { studio_claude: "DESKTOP_KEY_UNAVAILABLE" }, "a user without quota gets 409 DESKTOP_KEY_UNAVAILABLE; only the Claude kind is requested");

    // The served catalog only describes Claude.
    const desktopAccess = await integration.getAccessToken();
    r = await api("GET", "/api/v1/desktop/studio/catalog", { bearer: desktopAccess });
    const served = (await json(r)).data;
    assert.deepEqual(served.platform_text.map((e) => e.client_kind), ["studio_claude"]);
    assert.deepEqual([served.image, served.video], [[], []]);

    // 6. Give the user quota (admin), then the client's next sync issues keys.
    r = await api("POST", "/api/user/manage", { bearer: rootToken, body: { id: deskUser.id, action: "add_quota", mode: "add", value: 5_000_000 } });
    const upd = await json(r);
    assert.equal(upd.success, true, JSON.stringify(upd));
    assert.equal(await integration.refreshCatalogAndSync(true), true);
    const keys = { studio_claude: integration.getStudioKey("studio_claude") };
    assert.match(keys.studio_claude ?? "", /^sk-/);
    assert.equal(integration.getStudioKey("studio") ?? null, null);
    assert.equal(integration.getStudioKey("studio_openai") ?? null, null);
    const rows = await integration.db.select().from(integration.schema_exports.aiServiceConfigs);
    const active = rows.filter((row) => row.isActive);
    assert.equal(active.length, 1, JSON.stringify(rows.map((row) => [row.serviceType, row.provider, row.isActive])));
    assert.equal(active[0].serviceType, "text");
    assert.equal(active[0].provider, "anthropic");

    // Other client kinds are rejected with a 400 the client can parse.
    for (const kind of ["studio", "studio_openai", "workbench", "bogus"]) {
      r = await api("POST", "/api/v1/desktop/keys/ensure", { bearer: desktopAccess, body: { client_kind: kind } });
      const rejected = await json(r);
      assert.equal(r.status, 400, kind);
      assert.equal(rejected.success, false, kind);
      assert.equal(rejected.reason, "DESKTOP_CLIENT_KIND_UNSUPPORTED", kind);
    }

    // The issued key is a real relay key of this user (one, reused).
    r = await api("GET", "/api/token/?p=1&size=50", { bearer: (await (async () => {
      const j = new Jar();
      const res = await api("POST", "/api/user/login", { body: { username: "deskuser", password: "DeskPass!2026" }, jar: j });
      return (await json(res)).data.access_token;
    })()) });
    const tokens = await json(r);
    const names = (tokens.data?.items ?? tokens.data ?? []).map((t) => t.name).sort();
    assert.deepEqual(names, ["Fluxgate Agent (studio_claude)"]);
    r = await fetch(`${base}/v1/models`, { headers: { Authorization: `Bearer ${keys.studio_claude}` } });
    assert.equal(r.status, 200, "the desktop key authenticates on the relay API");
    assert.equal(await integration.refreshCatalogAndSync(true), true);
    assert.equal(integration.getStudioKey("studio_claude"), keys.studio_claude, "keys/ensure reuses the key");

    // 7. Refresh rotation, then key recovery after a relay 401.
    assert.equal(await integration.refreshAccessToken(), true);
    const recovered = await integration.reensurePlatformKeyOn401("studio_claude");
    assert.equal(recovered, keys.studio_claude);

    // 8. Logout revokes the desktop session on the server.
    const accessBefore = await integration.getAccessToken();
    await integration.logout();
    assert.equal(integration.getFluxgateStatus().logged_in, false);
    const disabled = await integration.db.select().from(integration.schema_exports.aiServiceConfigs);
    assert.equal(disabled.every((row) => !row.isActive), true);
    for (let i = 0; i < 20; i++) {
      r = await api("GET", "/api/v1/desktop/me", { bearer: accessBefore });
      if (r.status === 401) break;
      await new Promise((res) => setTimeout(res, 100));
    }
    assert.equal(r.status, 401, "revoke ends the desktop session");
  } catch (err) {
    console.error(gateway.output().slice(-3000));
    throw err;
  } finally {
    process.chdir(prior.cwd);
    if (prior.site === undefined) delete process.env.FLUXGATE_SITE_ORIGIN; else process.env.FLUXGATE_SITE_ORIGIN = prior.site;
    if (prior.sqlite === undefined) delete process.env.SQLITE_PATH; else process.env.SQLITE_PATH = prior.sqlite;
    integration?.db?.$client?.close();
    gateway.child.kill();
    await new Promise((res) => setTimeout(res, 500));
    await rm(workdir, { recursive: true, force: true }).catch(() => {});
  }
});
