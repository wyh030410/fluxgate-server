// Source checks for the public site in site/. No install step:
//
//   node --test tools/site-check/
//
// They cover what the site's own tests cannot see: links into the sub2api
// console, the response fields of the vendored sub2api source, and leftovers
// of the retired new-api site. The playground's own source check needs the
// TypeScript compiler, so it is in site/test/playground-source.test.ts.
import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync, readdirSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, "../..");
const SITE = path.join(REPO, "site");
const read = (...parts) => readFileSync(path.join(REPO, ...parts), "utf8");

const pageFiles = readdirSync(SITE, { withFileTypes: true }).flatMap((entry) => {
  if (entry.isFile() && entry.name.endsWith(".html")) return [entry.name];
  if (["dist", "node_modules", "src"].includes(entry.name) || !entry.isDirectory()) return [];
  return existsSync(path.join(SITE, entry.name, "index.html")) ? [`${entry.name}/index.html`] : [];
});
const sources = [
  ...pageFiles,
  ...readdirSync(path.join(SITE, "src"), { recursive: true })
    .map((name) => `src/${String(name).replaceAll("\\", "/")}`)
    .filter((name) => /\.(tsx?|css|html)$/.test(name)),
].map((name) => ({ name, text: read("site", name) }));

const siteText = [...sources, { name: "README.md", text: read("site/README.md") }];
const linesMatching = (pattern, files) =>
  files.flatMap(({ name, text }) => text.split("\n").flatMap((line, i) => (pattern.test(line) ? [`${name}:${i + 1}: ${line.trim().slice(0, 120)}`] : [])));

test("the public pages exist and are all built", () => {
  for (const page of ["home.html", "models.html", "docs.html", "playground.html", "connect.html"]) assert.ok(pageFiles.includes(page), page);
  const config = read("site/vite.config.ts");
  for (const page of pageFiles) assert.ok(config.includes(`'${page}'`), `${page} is not a build input`);
});

test("files referenced by the pages exist", () => {
  for (const page of pageFiles) {
    for (const [, url] of read("site", page).matchAll(/(?:src|href)="(\/[^"]*)"/g)) {
      const file = url.split(/[?#]/)[0];
      assert.ok(existsSync(path.join(SITE, file)) || existsSync(path.join(SITE, "public", file)), `${page} -> ${url}`);
    }
  }
});

test("the pages contain no inline script or style, which their CSP blocks", () => {
  for (const { name, text } of sources.filter(({ name }) => name.endsWith(".html"))) {
    assert.doesNotMatch(text, /<script(?![^>]*\bsrc=)|<style|\sstyle=|\son[a-z]+=/i, name);
  }
});

test("the documentation HTML contains nothing that can run or restyle the page", () => {
  // docs.tsx inserts these files with innerHTML. The CSP does not stop a meta refresh.
  // Character references are refused because they can spell javascript: unnoticed.
  const active = /<\/?script|[\s/"']on[a-z]+\s*=|javascript\s*:|<style|[\s/"']style\s*=|<(?:iframe|object|embed|form|meta|base|link)\b|[\s/"'](?:srcdoc|(?:form)?action)\s*=|&#|&(?:colon|tab|newline);/i;
  for (const bad of [
    "<script src=x>", "<img src=x onerror=a()>", "<svg/onload = a()>", '<a href="JavaScript:a()">', "<style>", '<p style="color:red">',
    '<iframe srcdoc="x">', '<form action="https://other.example/">', '<button formaction="/x">', '<meta http-equiv="refresh" content="0;url=/x">',
    '<a href="jav&#x61;script:a()">', '<a href="jav&#97;script:a()">', '<a href="javascript&colon;a()">', '<a href="java&Tab;script:a()">',
  ]) {
    assert.match(bad, active);
  }
  const files = readdirSync(path.join(SITE, "src/docs")).filter((name) => name.endsWith(".html"));
  assert.ok(files.length >= 2, "no documentation files");
  for (const name of files) assert.doesNotMatch(read("site/src/docs", name), active, name);
});

test("internal links lead to a site page, a page section, or a sub2api console route", () => {
  const routes = new Set([...read("src/sub2api/frontend/src/router/index.ts").matchAll(/^\s*path: '(\/[^']*)'/gm)].map((m) => m[1]));
  assert.ok(routes.has("/login") && routes.has("/keys"), "router paths not found");
  const home = read("site/src/pages/home.tsx");
  const links = sources.flatMap(({ name, text }) =>
    [...text.matchAll(/(?:href="|(?:home|models|docs|playground|login|register|dashboard|keys|usage|profile): ')(\/[^"'$]*)["']/g)].map((m) => ({ name, url: m[1] })),
  );
  assert.ok(links.length > 10, "no links found");
  const broken = links.filter(({ name, url }) => {
    const [target, hash] = url.split("#");
    const pathname = target.split("?")[0];
    if (pathname === "/") return hash ? !home.includes(`id="${hash}"`) : false;
    if (/^\/(brand|src)\//.test(pathname)) return false; // files: checked above
    if (pageFiles.includes(pathname.slice(1))) return false;
    if (pageFiles.includes(`${pathname.slice(1)}index.html`)) return false;
    // The two documents published in sub2api's settings (sign-in agreement).
    if (/^\/legal\/(terms|privacy)$/.test(pathname)) return !routes.has("/legal/:documentId");
    return !routes.has(pathname) || !name;
  });
  assert.deepEqual(broken, []);
});

test("links inside the documentation point at existing headings", () => {
  for (const language of ["zh", "en"]) {
    const html = read(`site/src/docs/${language}.html`);
    const client = read(`site/src/docs/client-${language}.html`);
    const ids = new Set([...html.matchAll(/\bid="([^"]+)"/g)].map((m) => m[1]));
    assert.ok(ids.size > 5, `${language}: no headings`);
    // The client's sections may not always be there, so the other articles must not link to them.
    const clientIds = [...client.matchAll(/\bid="([^"]+)"/g)].map((m) => m[1]);
    assert.ok(clientIds.length >= 3 && clientIds.every((id) => !ids.has(id) && id.startsWith(language === "en" ? "en-" : "client")));
    for (const [, id] of client.matchAll(/href="#([^"]+)"/g)) assert.ok(ids.has(id) || clientIds.includes(id), `client-${language}: #${id}`);
    for (const [, id] of html.matchAll(/href="#([^"]+)"/g)) assert.ok(ids.has(id), `${language}: #${id}`);
    assert.match(html, /ANTHROPIC_BASE_URL = "https:\/\/fluxgate\.tech"/);
    assert.match(html, /id="(?:en-)?why"/);
  }
});

test("nothing refers to the retired new-api site or to online payment", () => {
  const retired = /\/api\/(user|pricing|status|perf-metrics)\b|pending_contract|fg-(auth|nav|contract)|gate-v2|\/plaza\/|\/sign-(up|in)\b|\/wallet\b|\/usage-logs\b|\/console\b|\/purchase\b|\/legal\/(?!(?:terms|privacy)")|new-?api/i;
  const found = sources.flatMap(({ name, text }) =>
    text.split("\n").flatMap((line, i) => (retired.test(line) ? [`${name}:${i + 1}: ${line.trim().slice(0, 120)}`] : [])),
  );
  assert.deepEqual(found, []);
});

test("the site has no old client download and no desktop login", () => {
  // Any program can register fluxgate://, so a login must never be handed to it.
  const retired = /\/downloads?\/|#download|fluxgate:|oauth\/desktop|desktop\/token|(?:<a\b[^>]*\s|^\s*)download(?=[\s=>]|$)/i;
  for (const bad of ['<a href="/download/a.zip">', '<a href="/#download">', "<a href={url} download>", "        download", "fluxgate://callback"]) assert.match(bad, retired);
  assert.deepEqual(linesMatching(retired, siteText), []);
});

test("the client is offered only by the component that needs a valid manifest", () => {
  // Without /client/latest.json nothing may mention a client. site/scripts/screenshots.mjs checks the pages themselves.
  const offer = /\/client\/|\.exe\b|sha256sums|latest\.json|客户端|desktop client|windows (?:client|版)|安装包|installer/i;
  for (const bad of ['<a href="/client/a">', "下载 Windows 版", "SHA256SUMS.txt"]) assert.match(bad, offer);
  const allowed = ["src/docs/client-zh.html", "src/docs/client-en.html", "src/lib/client.ts", "src/components/ClientDownload.tsx", "README.md", "connect.html", "src/pages/connect.tsx", "src/lib/clientLogin.ts"];
  assert.deepEqual(linesMatching(offer, siteText.filter(({ name }) => !allowed.includes(name))), []);

  // The version and file name come from the manifest only.
  const fixed = /setup-\d|(?<![\d.])\d+\.\d+\.\d+(?![\d.])/i;
  for (const bad of ["Fluxgate-Setup-1.0.0-x64.exe", "1.0.0"]) assert.match(bad, fixed);
  assert.deepEqual(linesMatching(fixed, siteText.filter(({ name }) => allowed.includes(name))), []);
  assert.doesNotMatch(read("site/src/components/ClientDownload.tsx"), /innerHTML\s*=|dangerouslySetInnerHTML/);
});

test("the page that signs in the client hands the key to this computer only, encrypted", () => {
  const page = read("site/src/pages/connect.tsx"), login = read("site/src/lib/clientLogin.ts");
  // The only addresses it opens: the one from handOver(), and the console's sign-in.
  assert.deepEqual([...page.matchAll(/location\.(?:replace|assign)\(([^)]*)\)/g)].map((m) => m[1]), ["target", "consolePaths.login"]);
  assert.match(page, /const target = await handOver\(/);
  assert.deepEqual([...login.matchAll(/https?:\/\/[^/`'"]*/g)].map((m) => m[0]), ["http://127.0.0.1:${port}"]);
  assert.doesNotMatch(page + login, /localStorage|console\.|dangerouslySetInnerHTML/);
  assert.equal(page.split("clientKey(").length, 2, "the key is read once, for handOver()");
});

test("only clients that work with the Claude group are offered", () => {
  // The site sells Claude models only. Bring a client back together with a group that serves it.
  // Left out: plaza.ts names every platform sub2api can report, and models.ts the other models in the test results.
  const unsupported = /codex|gemini|responses api|\/v1\/responses|responses 接口/i;
  assert.deepEqual(sources.filter(({ name, text }) => !["src/lib/plaza.ts", "src/lib/models.ts"].includes(name) && unsupported.test(text)).map(({ name }) => name), []);
});

test("the site sends nobody to an interface the Claude Code only group refuses", () => {
  // Bring these back together with claude_code_only in deploy/sub2api/ops/admin-config.sh.
  const closed = /\/v1\/chat\/completions|from openai import|chat\.completions\.create|href=\{pages\.playground\}|pages\.playground\]|href="\/playground\.html/;
  assert.deepEqual(sources.filter(({ name, text }) => name !== "src/lib/chat.ts" && closed.test(text)).map(({ name }) => name), []);
  assert.match(read("deploy/sub2api/ops/admin-config.sh"), /claude_code_only: true/);
  assert.match(read("site/src/pages/playground.tsx"), /CLAUDE_CODE_ONLY: boolean = true/);
});

// Stops the owner's number from being turned back into a placeholder.
test("the yuan price of one US dollar of balance is a positive number", async () => {
  const { CNY_PER_USD } = await import("../../site/src/lib/price.ts");
  const valid = (value) => Number.isFinite(value) && value > 0;
  for (const bad of [null, undefined, "7", 0, -7, NaN, Infinity]) assert.ok(!valid(bad), String(bad));
  assert.ok(valid(CNY_PER_USD), `CNY_PER_USD in site/src/lib/price.ts is ${CNY_PER_USD}`);
});

test("discounts and yuan prices are computed, not written into the pages", () => {
  // The multiplier is set in sub2api and the yuan rate in price.ts, so a number in the text would go stale.
  const fixed = /[一二三四五六七八九\d]\s*折|\d\s*% (?:of|off|below)|比官方|美元余额 = \d|of balance = \d|[¥￥]\s*\d/;
  for (const bad of ["官方价三折", "2.75 折", "30% of official price", "比官方低 70%", "1 美元余额 = 7 元", "US$1 of balance = 7 yuan", "¥15"]) assert.match(bad, fixed);
  assert.deepEqual(sources.filter(({ text }) => fixed.test(text)).map(({ name }) => name), []);
});

test("the pages load nothing from another host", () => {
  const remote = /<(?:script|img|iframe|link)\b[^>]*(?:src|href)=["'{`]*(?:https?:)?\/\/|@import|url\(\s*["']?(?:https?:)?\/\//i;
  assert.deepEqual(sources.filter(({ text }) => remote.test(text)).map(({ name }) => name), []);
});

// The fixtures and the TypeScript types are written by hand, so compare both
// with the JSON tags of the Go structs that produce the real responses.
function goStruct(source, name) {
  const body = new RegExp(`type ${name} struct \\{\\n([\\s\\S]*?)\\n\\}`).exec(source.replaceAll("\r\n", "\n"))?.[1];
  assert.ok(body, `struct ${name} not found`);
  return new Map([...body.matchAll(/`json:"([^",]+)(,omitempty)?"`/g)].map((m) => [m[1], { optional: Boolean(m[2]) }]));
}
function tsFields(source, name) {
  const body = new RegExp(`interface ${name}\\b[^{]*\\{\\n([\\s\\S]*?)\\n\\}`).exec(source.replaceAll("\r\n", "\n"))?.[1];
  assert.ok(body, `interface ${name} not found`);
  return [...body.matchAll(/^ {2}(\w+)\??:/gm)].map((m) => m[1]);
}
const HANDLER = "src/sub2api/backend/internal/handler";
const go = {
  plaza: read(HANDLER, "model_plaza_handler.go"),
  channel: read(HANDLER, "available_channel_handler.go"),
  settings: read(HANDLER, "dto/settings.go"),
  types: read(HANDLER, "dto/types.go"),
};
const fixture = (name) => JSON.parse(readFileSync(path.join(HERE, "fixtures", name), "utf8")).data;
const known = (object, struct, where) => {
  for (const key of Object.keys(object)) assert.ok(struct.has(key), `${where}: sub2api does not send "${key}"`);
};

test("the model-plaza fixtures have the shape sub2api sends", () => {
  const structs = {
    response: goStruct(go.plaza, "modelPlazaResponse"),
    group: goStruct(go.plaza, "modelPlazaGroup"),
    model: goStruct(go.plaza, "modelPlazaModel"),
    official: goStruct(go.plaza, "modelPlazaOfficialPricing"),
    time: goStruct(go.plaza, "modelPlazaTimePricing"),
    period: goStruct(go.plaza, "modelPlazaTimePricingPeriod"),
    pricing: goStruct(go.channel, "userSupportedModelPricing"),
    interval: goStruct(go.channel, "userPricingIntervalDTO"),
  };
  const plazas = ["model-plaza.json", "model-plaza-launch.json"].map(fixture);
  for (const plaza of plazas) known(plaza, structs.response, "response");
  for (const group of plazas.flatMap((plaza) => plaza.groups)) {
    known(group, structs.group, group.name);
    for (const [key, { optional }] of structs.group) assert.ok(optional || key in group, `${group.name}: missing "${key}"`);
    for (const model of group.models) {
      known(model, structs.model, model.name);
      known(model.pricing, structs.pricing, `${model.name} pricing`);
      known(model.official_pricing ?? {}, structs.official, `${model.name} official`);
      for (const tier of [...model.pricing.intervals, ...(model.official_pricing?.intervals ?? [])]) known(tier, structs.interval, `${model.name} tier`);
      known(model.time_pricing ?? {}, structs.time, `${model.name} time pricing`);
      for (const period of model.time_pricing?.periods ?? []) known(period, structs.period, `${model.name} period`);
    }
  }
});

test("the settings fixture has the shape sub2api sends", () => {
  known(fixture("settings-public.json"), goStruct(go.settings, "PublicSettings"), "settings");
});

test("every response field the site reads is sent by sub2api", () => {
  const plaza = read("site/src/lib/plaza.ts");
  const keys = read("site/src/lib/keys.ts");
  const pairs = [
    [plaza, "Plaza", goStruct(go.plaza, "modelPlazaResponse")],
    [plaza, "PlazaGroup", goStruct(go.plaza, "modelPlazaGroup")],
    [plaza, "PlazaModel", goStruct(go.plaza, "modelPlazaModel")],
    [plaza, "TokenPrices", goStruct(go.channel, "userSupportedModelPricing")],
    [plaza, "ModelPricing", goStruct(go.channel, "userSupportedModelPricing")],
    [plaza, "PriceInterval", goStruct(go.channel, "userPricingIntervalDTO")],
    [read("site/src/lib/settings.ts"), "PublicSettings", goStruct(go.settings, "PublicSettings")],
    [read("site/src/lib/auth.ts"), "User", goStruct(go.types, "User")],
    [keys, "ListedKey", goStruct(go.types, "APIKey")],
  ];
  for (const [source, name, struct] of pairs) {
    const fields = tsFields(source, name);
    assert.ok(fields.length, name);
    for (const field of fields) assert.ok(struct.has(field), `${name}.${field} is not in the sub2api response`);
  }
});

test("the heading font has every character of the site", () => {
  const glyphs = new Set(read("site/src/assets/heading-glyphs.txt"));
  const missing = new Set(sources.filter(({ name }) => /^src\/.*\.(tsx?|html)$/.test(name)).flatMap(({ text }) => [...text].filter((c) => c > "\u2000" && !glyphs.has(c))));
  assert.deepEqual([...missing], [], "run site/scripts/subset-font.py");
});
