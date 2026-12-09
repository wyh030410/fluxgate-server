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

const REPO = path.resolve(WEB, "..");

test("the console's phone breakpoint matches fg-nav.js", () => {
  // On phones the console drawer carries the site links and fg-nav.js hides its
  // own phone menu; both must switch at the same width or a band of widths gets
  // two sets of site links (or none).
  const spa = readFileSync(path.join(REPO, "src/new-api/web/src/components/layout/lib/site-nav-in-sidebar.ts"), "utf8");
  const spaQuery = /FLUXGATE_PHONE_QUERY\s*=\s*'\(max-width:\s*(\d+)px\)'/.exec(spa);
  assert.ok(spaQuery, "FLUXGATE_PHONE_QUERY not found");
  const sidebar = readFileSync(path.join(REPO, "src/new-api/web/src/components/ui/sidebar.tsx"), "utf8");
  const nav = readFileSync(path.join(WEB, "brand/fg-nav.js"), "utf8");
  const found = {
    "ui/sidebar.tsx tap targets": [...sidebar.matchAll(/\[@media\(max-width:(\d+)px\)\]/g)].map((m) => m[1]),
    "fg-nav.js CSS": [...nav.matchAll(/@media\s*\(max-width:\s*(\d+)px\)\s*\{\s*\.fg-nav(?:-inner|-spa)/g)].map((m) => m[1]),
    "fg-nav.js matchMedia": [...nav.matchAll(/matchMedia\(\s*["'`]\(max-width:\s*(\d+)px\)["'`]\s*\)/g)].map((m) => m[1]),
  };
  for (const [where, list] of Object.entries(found)) assert.ok(list.length, `no phone breakpoint found in ${where}`);
  const widths = new Set([spaQuery[1], ...Object.values(found).flat()]);
  assert.deepEqual([...widths], [spaQuery[1]]);
});

test("every reference to /brand/fg-nav.js uses the same ?v=", () => {
  const sources = [
    ...files.filter((f) => f.endsWith(".html")),
    path.join(REPO, "deploy/nginx/fluxgate"),
  ];
  const versions = new Map();
  for (const f of sources) {
    for (const [, v] of readFileSync(f, "utf8").matchAll(/\/brand\/fg-nav\.js\?v=(\w+)/g)) {
      versions.set(`${path.relative(REPO, f)}#${versions.size}`, v);
    }
  }
  assert.ok(versions.size >= 3, "expected nginx and the static pages to load fg-nav.js");
  assert.deepEqual(new Set(versions.values()).size, 1, JSON.stringify(Object.fromEntries(versions)));
});
