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

test("the public pages exist and are all built", () => {
  for (const page of ["home.html", "models.html", "docs.html", "playground.html"]) assert.ok(pageFiles.includes(page), page);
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

/**
 * What is wrong with the values of `windowsClient` in links.ts. The client's build names the file after the
 * version. Only release versions pass, so a test build (0.6.5-qa-19ad676) cannot be published by mistake.
 */
function installerProblems({ version, href, file, sha256, size }) {
  const checks = {
    "a placeholder is left": ![version, href, file, sha256, size].some((value) => /placeholder/i.test(value)),
    "version is not a release like 1.2.3 or 1.2.3 r4": /^\d+\.\d+\.\d+(?: r\d+)?$/.test(version),
    "file is not named after the version": file === `Fluxgate-Setup-${version.replace(" ", "-")}-x64.exe`,
    "href is not /download/ and the file name": href === `/download/${file}`,
    "sha256 is not 64 hexadecimal digits": /^[0-9a-f]{64}$/i.test(sha256),
    "size does not start with whole bytes": /^(?:\d{1,3}(?:,\d{3})+|\d+) 字节/.test(size),
  };
  return Object.keys(checks).filter((problem) => !checks[problem]);
}

// Fails on purpose while the download is not ready: the page must not go live with placeholders.
test("the Windows download has its final values", async () => {
  const { windowsClient } = await import("../../site/src/lib/links.ts");
  assert.deepEqual(installerProblems(windowsClient), []);
});

test("the download check accepts a real release and notices each wrong value", () => {
  const release = (version, name = version.replace(" ", "-")) => {
    const file = `Fluxgate-Setup-${name}-x64.exe`;
    return { version, href: `/download/${file}`, file, sha256: "E5".repeat(32), size: "258,413,809 字节，约 246.44 MiB" };
  };
  for (const version of ["0.6.5", "0.6.5 r1"]) assert.deepEqual(installerProblems(release(version)), [], version);

  const good = release("0.6.5");
  for (const bad of [
    // The version and the file name do not belong together.
    release("0.6.5", "0.6.5-r1"), release("0.6.5 r1", "0.6.5"), release("0.6.5 r1", "0.6.5-r2"), release("0.6.5", "0.6.4"),
    // Test builds, also when the version says so too.
    ...["qa-19ad676", "qa", "dev", "test", "19ad676"].flatMap((mark) => [release("0.6.5", `0.6.5-${mark}`), release(`0.6.5-${mark}`), release(`0.6.5 ${mark}`)]),
    release(""),
    { ...good, href: `https://other.example${good.href}` }, { ...good, href: `${good.href}?x` },
    { ...good, sha256: "E5".repeat(31) }, { ...good, sha256: "G5".repeat(32) },
    { ...good, size: "246.44 MiB" }, { ...good, size: "258.4 字节" }, { ...good, size: "258,413,809 字节，PLACEHOLDER" },
  ]) {
    assert.notDeepEqual(installerProblems(bad), [], JSON.stringify(bad));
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
    if (/^\/(brand|src|download)\//.test(pathname)) return false; // files: checked above, or uploaded separately
    if (pageFiles.includes(pathname.slice(1))) return false;
    if (pageFiles.includes(`${pathname.slice(1)}index.html`)) return false;
    return !routes.has(pathname) || !name;
  });
  assert.deepEqual(broken, []);
});

test("links inside the documentation point at existing headings", () => {
  for (const language of ["zh", "en"]) {
    const html = read(`site/src/docs/${language}.html`);
    const ids = new Set([...html.matchAll(/\bid="([^"]+)"/g)].map((m) => m[1]));
    assert.ok(ids.size > 5, `${language}: no headings`);
    for (const [, id] of html.matchAll(/href="#([^"]+)"/g)) assert.ok(ids.has(id), `${language}: #${id}`);
    assert.match(html, /https:\/\/fluxgate\.tech\/v1/);
  }
});

test("nothing refers to the retired new-api site or to online payment", () => {
  const retired = /\/api\/(user|pricing|status|perf-metrics)\b|pending_contract|fg-(auth|nav|contract)|gate-v2|\/plaza\/|\/sign-(up|in)\b|\/wallet\b|\/usage-logs\b|\/console\b|\/purchase\b|\/legal\/|new-?api/i;
  const found = sources.flatMap(({ name, text }) =>
    text.split("\n").flatMap((line, i) => (retired.test(line) ? [`${name}:${i + 1}: ${line.trim().slice(0, 120)}`] : [])),
  );
  assert.deepEqual(found, []);
});

test("only clients that work with the Claude group are offered", () => {
  // The site sells Claude models only. Bring a client back together with a group that serves it.
  // plaza.ts is left out: it names every platform sub2api can report.
  const unsupported = /codex|gemini|responses api|\/v1\/responses|responses 接口/i;
  assert.deepEqual(sources.filter(({ name, text }) => name !== "src/lib/plaza.ts" && unsupported.test(text)).map(({ name }) => name), []);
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

test("the model-plaza fixture has the shape sub2api sends", () => {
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
  const plaza = fixture("model-plaza.json");
  known(plaza, structs.response, "response");
  for (const group of plaza.groups) {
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
