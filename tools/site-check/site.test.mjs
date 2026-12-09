// Static checks for the hand-written site in web/ (served by nginx from
// /var/www/fluxgate). Catches syntax errors and broken local asset links
// before a page is copied to the server.
//
//   node --test tools/site-check/
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync, readdirSync, existsSync, statSync } from "node:fs";
import { spawnSync } from "node:child_process";
import path from "node:path";
import { fileURLToPath } from "node:url";

const WEB = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../web");

function walk(dir) {
  return readdirSync(dir).flatMap((name) => {
    const p = path.join(dir, name);
    return statSync(p).isDirectory() ? walk(p) : [p];
  });
}
const files = walk(WEB);
const rel = (p) => path.relative(WEB, p);

test("every web/**/*.js file parses", () => {
  const broken = [];
  for (const f of files.filter((f) => f.endsWith(".js"))) {
    const r = spawnSync(process.execPath, ["--check", f], { encoding: "utf8" });
    if (r.status !== 0) broken.push(`${rel(f)}: ${r.stderr.trim().split("\n").slice(0, 4).join(" ")}`);
  }
  assert.deepEqual(broken, []);
});

test("every web/**/*.json file is valid JSON", () => {
  const broken = [];
  for (const f of files.filter((f) => f.endsWith(".json"))) {
    try {
      JSON.parse(readFileSync(f, "utf8"));
    } catch (e) {
      broken.push(`${rel(f)}: ${e.message}`);
    }
  }
  assert.deepEqual(broken, []);
});

test("local assets referenced by web/*.html exist in web/", () => {
  // Site-absolute links to files with an asset extension must be served from
  // web/. Extensionless paths (/dashboard, /keys) belong to the new-api SPA.
  const ASSET = /\.(js|css|svg|png|jpg|jpeg|webp|ico|json)$/i;
  const missing = [];
  for (const f of files.filter((f) => f.endsWith(".html"))) {
    const html = readFileSync(f, "utf8");
    for (const [, url] of html.matchAll(/(?:src|href)\s*=\s*["']([^"']+)["']/g)) {
      if (!url.startsWith("/") || url.startsWith("//")) continue;
      const p = url.split(/[?#]/)[0];
      if (!ASSET.test(p) || p.startsWith("/download/")) continue;
      if (!existsSync(path.join(WEB, p))) missing.push(`${rel(f)} -> ${url}`);
    }
  }
  assert.deepEqual(missing, []);
});
