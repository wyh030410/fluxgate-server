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

test("public auth never treats a cached profile as a verified session", () => {
  const auth = readFileSync(path.join(WEB, "brand/fg-auth.js"), "utf8");
  assert.match(auth, /function verifiedUserFromServer\(d\)/);
  assert.match(auth, /!user \|\| !user\.id \|\| !session \|\| !session\.sid/);
  assert.match(auth, /gateway owns identity, expiry and revocation semantics/);
  assert.doesNotMatch(auth, /if \(c\) return Promise\.resolve\(c\)/);
  assert.doesNotMatch(auth, /if \(c\) renderUser\(c\)/);
});

test("auth browser fixture is tooling only and declares its simulated limits", () => {
  const fixture = path.join(REPO, "tools/site-check/fg-auth-fixture-server.mjs");
  const source = readFileSync(fixture, "utf8");
  assert.match(source, /Deliberately fake, local-only browser fixture/);
  assert.match(source, /literal non-secret test marker/);
  assert.match(source, /username !== 'fixture-user'/);
  assert.match(source, /__fixture\/valid/);
  assert.match(source, /__fixture\/expired/);
  assert.equal(existsSync(path.join(WEB, "fg-auth-fixture-server.mjs")), false);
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

test("public model page uses the pricing configuration and documents unknown data", () => {
  const models = readFileSync(path.join(WEB, "models.html"), "utf8");
  const tag = /<model-plaza\s+([^>]+)>/.exec(models)?.[1] || "";
  assert.match(tag, /\bapi="\/api\/pricing"/);
  assert.match(tag, /\bofficial="\/plaza\/official\.json"/);
  assert.match(tag, /\bno-key\b/);
  assert.match(tag, /\bno-perf\b/);
  assert.doesNotMatch(tag, /data-key-open/);
  assert.doesNotMatch(models, /href="\/keys"/);
  assert.doesNotMatch(models, /FLUXGATE_CATALOG|function render\(\)/);
  assert.match(models, /<section class="how">/);
  assert.doesNotMatch(models, /<section class="how reveal">/);
  assert.match(models, /https:\/\/fluxgate\.tech\/v1/);
  assert.match(models, /5 分钟.*1 小时/);
  assert.match(models, /暂无数据/);
  assert.match(models, /GET \/v1\/models/);
});

test("public pricing and status pending-contract responses are explicit and retry-aware", () => {
  const models = readFileSync(path.join(WEB, "models.html"), "utf8");
  const plaza = readFileSync(path.join(WEB, "plaza/plaza.js"), "utf8");
  const home = readFileSync(path.join(WEB, "home.html"), "utf8");
  const auth = readFileSync(path.join(WEB, "brand/fg-auth.js"), "utf8");
  for (const source of [plaza, home, auth]) {
    assert.match(source, /pending_contract/);
    assert.match(source, /Retry-After/);
  }
  assert.match(plaza, /未显示任何参考价/);
  assert.match(plaza, /状态未显示/);
  assert.match(plaza, /当前价格仍来自公开价格接口/);
  assert.match(home, /公开模型目录暂不可用/);
  assert.match(auth, /登录方式和开放状态未确认/);
  assert.match(models, /\bno-perf\b/, "optional perf must not gate the public price page");
});

test("documentation contains no unresolved public host placeholder", () => {
  const docs = readFileSync(path.join(WEB, "docs.html"), "utf8");
  assert.doesNotMatch(docs, /YOUR-DOMAIN/);
  assert.match(docs, /https:\/\/fluxgate\.tech\/v1/);
});

const REPO = path.resolve(WEB, "..");

test("the console's phone breakpoint matches fg-nav.js", () => {
  // On phones the console drawer carries the site links and fg-nav.js hides its
  // own phone menu; both must switch at the same width or a band of widths gets
  // two sets of site links (or none).
  const spa = readFileSync(path.join(REPO, "src/new-api/web/src/components/layout/lib/site-nav-in-sidebar.ts"), "utf8");
  const spaQuery = /FLUXGATE_PHONE_QUERY\s*=\s*'\(max-width:\s*(\d+)px\)'/.exec(spa);
  assert.ok(spaQuery, "FLUXGATE_PHONE_QUERY not found");
  const nav = readFileSync(path.join(WEB, "brand/fg-nav.js"), "utf8");
  const found = {
    "fg-nav.js CSS": [...nav.matchAll(/@media\s*\(max-width:\s*(\d+)px\)\s*\{\s*\.fg-nav(?:-inner|-spa)/g)].map((m) => m[1]),
    "fg-nav.js matchMedia": [...nav.matchAll(/matchMedia\(\s*["'`]\(max-width:\s*(\d+)px\)["'`]\s*\)/g)].map((m) => m[1]),
  };
  for (const [where, list] of Object.entries(found)) assert.ok(list.length, `no phone breakpoint found in ${where}`);
  const widths = new Set([spaQuery[1], ...Object.values(found).flat()]);
  assert.deepEqual([...widths], [spaQuery[1]]);
});

test("the 761-767px band between the phone header and the docked sidebar has one layout", () => {
  // Between fg-nav.js's phone breakpoint and the width where the SPA docks its
  // sidebar, the header shows its desktop links while the sidebar is a drawer.
  // The drawer's 44px tap targets must cover every width the drawer exists at,
  // and fg-nav.js's in-between rule for the drawer button must span exactly
  // that band, so no width falls between two layouts.
  const spa = readFileSync(path.join(REPO, "src/new-api/web/src/components/layout/lib/site-nav-in-sidebar.ts"), "utf8");
  const phone = Number(/FLUXGATE_PHONE_QUERY\s*=\s*'\(max-width:\s*(\d+)px\)'/.exec(spa)[1]);
  const mobile = readFileSync(path.join(REPO, "src/new-api/web/src/hooks/use-mobile.ts"), "utf8");
  const docked = Number(/MOBILE_BREAKPOINT\s*=\s*(\d+)/.exec(mobile)[1]);
  const sidebar = readFileSync(path.join(REPO, "src/new-api/web/src/components/ui/sidebar.tsx"), "utf8");
  assert.match(sidebar, /'\[&_\[data-sidebar=menu-button\]\]:min-h-11 \[&_\[data-sidebar=menu-sub-button\]\]:min-h-11'/,
    "the mobile sheet's 44px rule must apply at every width the sheet renders (no media query)");
  const nav = readFileSync(path.join(WEB, "brand/fg-nav.js"), "utf8");
  const band = [...nav.matchAll(/@media\s*\(min-width:\s*(\d+)px\)\s*and\s*\(max-width:\s*(\d+)px\)\s*\{\s*\.fg-nav-spa\.has-sidebar \.fg-nav-side\{[^}]*height:44px/g)];
  assert.equal(band.length, 1, "fg-nav.js 44px drawer-button rule for the in-between band not found");
  assert.deepEqual([Number(band[0][1]), Number(band[0][2])], [phone + 1, docked - 1]);
});

test("the console drawer button keeps a 44px-wide tap target wherever the drawer exists", () => {
  // .fg-nav-side sits in a flex row; without flex:none the header's inline links
  // (761-767px) or a long account name (phones) squeeze it below 44px wide.
  const nav = readFileSync(path.join(WEB, "brand/fg-nav.js"), "utf8");
  const noShrink = /(?:flex:none|flex-shrink:0)/;
  const phoneRule = /@media\s*\(max-width:\s*\d+px\)\s*\{[^@]*?\.fg-nav-spa\.has-sidebar \.fg-nav-side\{([^}]*)\}/.exec(nav);
  assert.ok(phoneRule, "fg-nav.js phone rule for the drawer button not found");
  assert.match(phoneRule[1], noShrink, "phone drawer button must not shrink");
  const bandRule = /@media\s*\(min-width:\s*\d+px\)\s*and\s*\(max-width:\s*\d+px\)\s*\{\s*\.fg-nav-spa\.has-sidebar \.fg-nav-side\{([^}]*)\}/.exec(nav);
  assert.ok(bandRule, "fg-nav.js 761-767px rule for the drawer button not found");
  assert.match(bandRule[1], noShrink, "761-767px drawer button must not shrink");
  assert.match(bandRule[1], /width:44px/);
});

test("every reference to /brand/fg-nav.js carries the same ?v=", () => {
  // /brand/ is cached for a day, so every page that loads fg-nav.js (the static
  // pages in web/ and the nginx sub_filter that injects it into the SPA) must
  // bump ?v= together. Scan every tracked HTML / nginx / template file rather
  // than a fixed list, so a new reference cannot slip in without a version.
  const tracked = spawnSync("git", ["ls-files", "-z"], { cwd: REPO, encoding: "utf8" });
  assert.equal(tracked.status, 0, tracked.stderr);
  const sources = tracked.stdout
    .split("\0")
    .filter((f) => f && !f.includes("node_modules/"))
    .filter((f) => /\.(html?|conf|tmpl|template)$/i.test(f) || f.startsWith("deploy/nginx/"));
  const refs = [];
  for (const f of sources) {
    const text = readFileSync(path.join(REPO, f), "utf8");
    text.split("\n").forEach((line, i) => {
      for (const m of line.matchAll(/\/brand\/fg-nav\.js(\?[^"'\s>]*)?/g)) {
        const v = /^\?(?:.*&)?v=([\w.-]+)/.exec(m[1] || "");
        refs.push({ where: `${f}:${i + 1}`, version: v ? v[1] : null });
      }
    });
  }
  assert.ok(refs.some((r) => r.where.startsWith("deploy/nginx/")), "expected deploy/nginx to inject fg-nav.js");
  assert.ok(refs.some((r) => r.where.startsWith("web/")), "expected the static pages in web/ to load fg-nav.js");
  const unversioned = refs.filter((r) => !r.version).map((r) => r.where);
  assert.deepEqual(unversioned, [], "fg-nav.js references without ?v=");
  const versions = new Set(refs.map((r) => r.version));
  assert.equal(versions.size, 1, `fg-nav.js references disagree on ?v=: ${JSON.stringify(refs)}`);
});
