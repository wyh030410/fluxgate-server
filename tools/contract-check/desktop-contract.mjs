// Extracts the Fluxgate Agent desktop contract from the new-api source and
// from docs/DESKTOP-LOGIN.md so the two can be compared. No dependencies:
// it reads files with regular expressions, so it relies on the conventions
// used in src/new-api/router/*desktop*.go and the docs endpoint table.
import { readFileSync, readdirSync, existsSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

export const REPO_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
export const NEW_API = path.join(REPO_ROOT, "src/new-api");
export const DOC = path.join(REPO_ROOT, "docs/DESKTOP-LOGIN.md");

// Prefixes of the router variables that desktop route files receive.
const ROOT_PREFIXES = { router: "", engine: "", apiRouter: "/api" };
const ROUTE_RE = /\b(\w+)\.(GET|POST|PUT|PATCH|DELETE)\(\s*"([^"]*)"/g;
const GROUP_RE = /\b(\w+)\s*:?=\s*(\w+)\.Group\(\s*"([^"]*)"/g;

function desktopFiles(dir, { tests = false } = {}) {
  const abs = path.join(NEW_API, dir);
  if (!existsSync(abs)) return [];
  return readdirSync(abs)
    .filter((f) => f.endsWith(".go") && /desktop/i.test(f) && (tests || !f.endsWith("_test.go")))
    .map((f) => path.join(abs, f));
}

/** Routes registered in src/new-api/router/*desktop*.go as "METHOD /full/path". */
export function serverRoutes() {
  const routes = new Set();
  const unresolved = [];
  for (const file of desktopFiles("router")) {
    const src = readFileSync(file, "utf8");
    const prefixes = { ...ROOT_PREFIXES };
    for (const [, name, parent, p] of src.matchAll(GROUP_RE)) {
      if (parent in prefixes) prefixes[name] = prefixes[parent] + p;
      else unresolved.push(`${path.relative(REPO_ROOT, file)}: group ${name} on unknown ${parent}`);
    }
    for (const [, recv, method, p] of src.matchAll(ROUTE_RE)) {
      if (!(recv in prefixes)) {
        unresolved.push(`${path.relative(REPO_ROOT, file)}: ${method} "${p}" on unknown router variable ${recv}`);
        continue;
      }
      routes.add(`${method} ${prefixes[recv] + p}`);
    }
  }
  return { routes, unresolved };
}

/** Routes listed in the "Endpoints" table of docs/DESKTOP-LOGIN.md. */
export function documentedRoutes(doc = readFileSync(DOC, "utf8")) {
  const routes = new Set();
  for (const line of doc.split("\n")) {
    const m = line.match(/^\|\s*`([A-Z|]+)\s+(\/[^`\s]+)`\s*\|/);
    if (!m) continue;
    for (const method of m[1].split("|")) routes.add(`${method} ${m[2]}`);
  }
  return routes;
}

/** Reason codes the server can return, from desktop controller/middleware/service/model files. */
export function serverReasons() {
  const reasons = new Set();
  const files = ["controller", "middleware", "service", "model"].flatMap((d) => desktopFiles(d));
  for (const file of files) {
    const src = readFileSync(file, "utf8");
    for (const [, r] of src.matchAll(/Reason:\s*"([A-Z][A-Z0-9_]+)"/g)) reasons.add(r);
    for (const [, r] of src.matchAll(/desktopErr\([^,]+,\s*"([A-Z][A-Z0-9_]+)"/g)) reasons.add(r);
  }
  return reasons;
}

/** UPPER_CASE reason codes mentioned anywhere in the doc (backticked or not). */
export function documentedReasons(doc = readFileSync(DOC, "utf8")) {
  return new Set([...doc.matchAll(/\b[A-Z][A-Z0-9]*_[A-Z0-9_]+\b/g)].map((m) => m[0]));
}

// ---- Fluxgate Agent client (read-only, optional) ----

const AGENT_FILES = [
  "apps/backend/src/integration/fluxgate.ts",
  "apps/backend/src/integration/fluxgate-workbench-key.ts",
  "apps/backend/src/integration/gateway-errors.ts",
  "apps/backend/src/integration/platform-session.ts"
];

/** Server paths and reason codes referenced by the Fluxgate Agent client code. */
export function agentContract(agentDir) {
  const paths = new Set();
  const reasons = new Set();
  for (const rel of AGENT_FILES) {
    const file = path.join(agentDir, rel);
    if (!existsSync(file)) continue;
    const src = readFileSync(file, "utf8");
    for (const [, p] of src.matchAll(/["'`](\/(?:api|oauth|studio)\/[A-Za-z0-9_\/{}-]+)/g)) paths.add(p.replace(/\/+$/, ""));
    for (const [, r] of src.matchAll(/["'`]((?:DESKTOP|WORKBENCH)_[A-Z0-9_]+)["'`]/g)) reasons.add(r);
  }
  return { paths, reasons };
}

/** Strips the method from "METHOD /path" entries. */
export const pathsOf = (routes) => new Set([...routes].map((r) => r.split(" ")[1]));
