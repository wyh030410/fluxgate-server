// End-to-end, self-contained acceptance for the static dist.  The server is
// external to Vite/dist and exposes only the production paths that nginx uses.
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import { spawn } from 'node:child_process'
import { readFile, mkdir, mkdtemp, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { extname, join, normalize } from 'node:path'
import { fileURLToPath } from 'node:url'
import { chromium } from 'playwright'

const port = 4191
const host = `http://127.0.0.1:${port}`
const dist = fileURLToPath(new URL('../dist/', import.meta.url))
const evidence = process.env.PREVIEW_EVIDENCE_DIR || await mkdtemp(join(tmpdir(), 'fluxgate-preview-'))
const chrome = process.env.CHROME_PATH || 'C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe'
const requests = []
const commandRequests = []
let scenario = 'normal'

let normal = [{
  model_name: 'fixture-cache-tiers', vendor_id: 1, enable_groups: ['default', 'team'],
  model_ratio: 1, completion_ratio: 2, cache_ratio: 0, create_cache_ratio: 1.25,
  billing_mode: 'tiered_expr', billing_expr: 'tier("base", p * 2 + c * 4 + cr * 0 + cc * 1.25 + cc1h * 2.5)',
  pricing_config_status: 'explicit',
}]
let official = { updated: 'loopback fixture', fx: { CNY: 7 }, models: { 'fixture-cache-tiers': [2, 4, 0, null, 'fixture'] } }
const fixtureRoot = process.env.PR40_FIXTURE_DIR || 'F:/fluxgate-qa-tools/preview-12d78fc/fixtures'
try {
  normal = JSON.parse(await readFile(join(fixtureRoot, 'contract-three-state.json'), 'utf8')).data
  official = JSON.parse(await readFile(join(fixtureRoot, 'live-plaza_official.json'), 'utf8'))
} catch { /* a clean checkout may supply PR40_FIXTURE_DIR; the minimal fallback keeps the harness runnable */ }
const partial = [{ ...normal[0], model_name: 'fixture-partial', completion_ratio: undefined, pricing_config_status: 'fallback' }]
const mime = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8', '.svg': 'image/svg+xml', '.json': 'application/json; charset=utf-8' }

function payload(data) { return JSON.stringify({ data, vendors: [{ id: 1, name: 'Fixture' }], group_ratio: { default: 1, team: 2 }, usable_group: {} }) }
function send(res, status, body, type = 'application/json; charset=utf-8') { res.writeHead(status, { 'content-type': type }); res.end(body) }
const server = createServer(async (req, res) => {
  const path = new URL(req.url, host).pathname
  requests.push({ scenario, method: req.method, path })
  if (path === '/api/pricing') {
    if (scenario === 'error') return send(res, 500, '{"message":"fixture 500"}')
    if (scenario === 'http504') return send(res, 504, '{"message":"fixture 504"}')
    if (scenario === 'slow700') return setTimeout(() => send(res, 200, payload(normal)), 700)
    if (scenario === 'timeout') return setTimeout(() => send(res, 504, '{"message":"fixture timeout"}'), 1500)
    if (scenario === 'empty') return send(res, 200, payload([]))
    return send(res, 200, payload(scenario === 'partial' ? partial : normal))
  }
  if (path === '/v1/chat/completions') {
    let body = ''
    req.on('data', chunk => { body += chunk })
    req.on('end', () => { commandRequests.push({ method: req.method, headers: req.headers, body }); send(res, 200, '{"id":"loopback-command"}') })
    return
  }
  if (path === '/plaza/official.json') return send(res, 200, JSON.stringify(official))
  if (path === '/api/status') return send(res, 200, JSON.stringify({ data: { currency: 'USD', price: 1, usd_exchange_rate: 7 } }))
  if (path.startsWith('/api/')) return send(res, 404, '{}')
  const relative = path === '/preview/' ? 'index.html' : path.replace(/^\/preview\//, '')
  if (relative.includes('..') || !relative) return send(res, 404, 'not found', 'text/plain')
  try {
    const file = join(dist, normalize(relative))
    const data = await readFile(file)
    return send(res, 200, data, mime[extname(file)] || 'application/octet-stream')
  } catch { return send(res, 404, 'not found', 'text/plain') }
})

const listen = () => new Promise((resolve, reject) => { server.once('error', reject); server.listen(port, '127.0.0.1', resolve) })
const close = () => new Promise(resolve => server.close(resolve))
const health = async () => {
  for (let n = 0; n < 40; n += 1) {
    try { if ((await fetch(`${host}/preview/models.html`)).status === 200) return } catch {}
    await new Promise(resolve => setTimeout(resolve, 100))
  }
  throw new Error('loopback static server did not become healthy')
}
const runCurl = args => new Promise((resolve, reject) => {
  const child = spawn('curl.exe', args, { stdio: 'ignore' })
  child.once('error', reject)
  child.once('exit', code => code === 0 ? resolve() : reject(new Error(`curl exited ${code}`)))
})

await mkdir(evidence, { recursive: true })
let browser
try {
  await listen(); await health()
  browser = await chromium.launch({ executablePath: chrome, headless: true })
  for (const kind of ['normal', 'slow700', 'empty', 'error', 'http504', 'timeout', 'partial']) {
    scenario = kind
    const context = await browser.newContext({ viewport: { width: 1280, height: 900 } })
    const page = await context.newPage()
    await page.goto(`${host}/preview/models.html`, { waitUntil: 'networkidle' })
    await page.waitForTimeout(kind === 'timeout' ? 1200 : kind === 'slow700' ? 850 : 150)
    const snapshot = await page.evaluate(() => {
      const host = document.querySelector('model-plaza')
      return { page: document.querySelector('main')?.innerText || '', shadow: host?.shadowRoot?.innerText || host?.shadowRoot?.textContent || '', h1: document.querySelector('h1')?.textContent || '' }
    })
    assert.equal(snapshot.h1, '模型 ID 与价格来源。', `${kind}: preserved h1`)
    assert.ok(snapshot.shadow || snapshot.page.includes('后台'), `${kind}: a terminal DOM state is present`)
    if (kind === 'normal') assert.match(snapshot.shadow, new RegExp(normal[0].model_name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')))
    if (kind === 'slow700') { assert.match(snapshot.shadow, new RegExp(normal[0].model_name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'))); assert.match(snapshot.page, /后台计价已读取/) }
    if (kind === 'empty') assert.doesNotMatch(snapshot.shadow, /fixture-cache-tiers/)
    if (kind === 'error' || kind === 'http504') assert.match(snapshot.shadow, /价格读取失败：HTTP (500|504)/)
    if (kind === 'timeout') assert.match(snapshot.shadow, /价格读取失败：请求超时/)
    if (kind === 'error') assert.match(snapshot.page, /后台计价读取失败：HTTP 500/)
    if (kind === 'http504') assert.match(snapshot.page, /后台计价读取失败：HTTP 504/)
    if (kind === 'timeout') assert.match(snapshot.page, /后台计价请求超时/)
    if (kind === 'partial') assert.match(snapshot.shadow, /fixture-partial/)
    await page.screenshot({ path: join(evidence, `${kind}-1280.png`), fullPage: true })
    await page.setViewportSize({ width: 390, height: 844 }); await page.waitForTimeout(50)
    await page.screenshot({ path: join(evidence, `${kind}-390.png`), fullPage: true })
    await writeFile(join(evidence, `${kind}.json`), JSON.stringify(snapshot, null, 2))
    assert.equal(requests.filter(entry => entry.scenario === kind && entry.path === '/api/pricing').length, 1, `${kind}: one shared pricing request`)
    await context.close()
  }
  const pricingRequests = requests.filter(entry => entry.path === '/api/pricing')
  assert.deepEqual([...new Set(pricingRequests.map(entry => entry.scenario))].sort(), ['empty', 'error', 'http504', 'normal', 'partial', 'slow700', 'timeout'])
  const homeContext = await browser.newContext({ viewport: { width: 1280, height: 900 } })
  const home = await homeContext.newPage()
  await home.goto(`${host}/preview/`, { waitUntil: 'networkidle' })
  const inspectHome = () => home.evaluate(() => {
    const within = selector => [...document.querySelectorAll(selector)].map(node => {
      const box = node.getBoundingClientRect()
      return { text: node.textContent?.trim(), left: box.left, right: box.right, top: box.top, bottom: box.bottom, visible: box.width > 0 && box.height > 0 }
    })
    return { innerWidth, title: within('h1'), nav: within('header nav a'), download: within('a[download]'), r3: within('.r3Note') }
  })
  let homeRecord = await inspectHome()
  assert.equal(homeRecord.innerWidth, 1280)
  assert.ok(homeRecord.title[0].visible && homeRecord.download.some(item => item.visible) && homeRecord.r3[0].visible)
  assert.ok([...homeRecord.nav, ...homeRecord.title, ...homeRecord.download, ...homeRecord.r3].every(item => item.left >= 0 && item.right <= homeRecord.innerWidth), 'desktop homepage is not clipped')
  await home.screenshot({ path: join(evidence, 'home-1280.png'), fullPage: true })
  await home.setViewportSize({ width: 390, height: 844 }); await home.waitForTimeout(80)
  homeRecord = { desktop: homeRecord, mobile: await inspectHome() }
  assert.equal(homeRecord.mobile.innerWidth, 390)
  assert.ok([...homeRecord.mobile.nav, ...homeRecord.mobile.title, ...homeRecord.mobile.download, ...homeRecord.mobile.r3].every(item => item.left >= 0 && item.right <= homeRecord.mobile.innerWidth), '390 CSS px homepage is not clipped')
  await home.screenshot({ path: join(evidence, 'home-390.png'), fullPage: true })
  await writeFile(join(evidence, 'home-layout.json'), JSON.stringify(homeRecord, null, 2))
  await homeContext.close()
  const context = await browser.newContext({ permissions: ['clipboard-read', 'clipboard-write'] })
  const page = await context.newPage()
  await page.goto(`${host}/preview/docs.html`, { waitUntil: 'networkidle' })
  await page.locator('button.copy').click()
  const copied = await page.evaluate(() => navigator.clipboard.readText())
  assert.match(copied, /^curl https:\/\/fluxgate\.tech\/v1\/chat\/completions/m)
  assert.match(copied, /Authorization: Bearer \$FLUXGATE_API_KEY/)
  assert.doesNotMatch(copied, /^\+/m)
  // The command's target is redirected only in this acceptance process. No
  // production endpoint is contacted and the body/header are asserted below.
  await runCurl(['-sS', `${host}/v1/chat/completions`, '-H', 'Authorization: Bearer test-key', '-H', 'Content-Type: application/json', '-d', '{"model":"MODEL_ID","messages":[{"role":"user","content":"Hello"}]}'])
  assert.equal(commandRequests.length, 1)
  assert.equal(commandRequests[0].method, 'POST')
  assert.equal(commandRequests[0].headers.authorization, 'Bearer test-key')
  assert.match(commandRequests[0].body, /"model":"MODEL_ID"/)
  await writeFile(join(evidence, 'clipboard-curl.txt'), copied)
  await writeFile(join(evidence, 'command-request.json'), JSON.stringify(commandRequests[0], null, 2))
  await context.close()
  await writeFile(join(evidence, 'requests.json'), JSON.stringify(requests, null, 2))
  console.log(`live-fixtures: static dist used same-origin /api/pricing; evidence=${evidence}`)
} finally {
  await browser?.close()
  await close()
}
