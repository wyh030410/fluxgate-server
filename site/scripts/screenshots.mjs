// Drives the built site in installed Chrome, headless, against fixture data:
// checks each page's main path and saves screenshots.
//
//   npm run build && npm run screenshots -- <output directory>
import assert from 'node:assert/strict'
import { mkdirSync } from 'node:fs'
import path from 'node:path'
import { chromium } from 'playwright'
import { keys, REPLY, startServer, TOKEN } from './fixture-server.mjs'

const out = process.argv[2]
if (!out) throw new Error('usage: npm run screenshots -- <output directory>')
mkdirSync(out, { recursive: true })

const SIZES = { desktop: { width: 1440, height: 900 }, mobile: { width: 390, height: 844 } }
const PAGES = {
  home: ['/', 'Claude 对话'],
  models: ['/models.html', 'claude-opus-5-5'],
  docs: ['/docs.html', '零基础 API 快速入门'],
  playground: ['/playground.html', '操练场'],
}

const server = await startServer()
const browser = await chromium.launch({ channel: 'chrome', headless: true })
const problems = []

async function open(size, signedIn, theme = 'dark') {
  const context = await browser.newContext({ viewport: SIZES[size], reducedMotion: 'reduce', locale: 'zh-CN' })
  await context.addInitScript(([token, value]) => {
    if (token) localStorage.setItem('auth_token', token)
    localStorage.setItem('theme', value)
  }, [signedIn ? TOKEN : '', theme])
  context.setDefaultTimeout(8000)
  const page = await context.newPage()
  page.on('pageerror', (error) => problems.push(`${page.url()}: ${error}`))
  page.on('console', (message) => message.type() === 'error' && problems.push(`${page.url()}: ${message.text()}`))
  page.on('request', (request) => {
    if (!request.url().startsWith(server.origin)) problems.push(`request to another host: ${request.url()}`)
  })
  return page
}

async function shoot(size, signedIn) {
  const page = await open(size, signedIn)
  const who = signedIn ? 'signed-in' : 'guest'
  for (const [name, [url, text]] of Object.entries(PAGES)) {
    await page.goto(server.origin + url, { waitUntil: 'networkidle' })
    await page.getByRole('heading', { name: text }).first().waitFor()
    await page.locator(signedIn ? '.menu summary' : '.account a').first().waitFor()
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)
    if (overflow > 0) problems.push(`${name} ${size}: ${overflow}px wider than the screen`)
    await page.screenshot({ path: path.join(out, `${name}-${who}-${size}.png`), fullPage: true })
  }
  await page.context().close()
}

async function interactions() {
  const page = await open('desktop', true)
  // Top-up shows the contact dialog, not a payment page.
  await page.goto(server.origin, { waitUntil: 'networkidle' })
  await page.locator('.menu summary').click()
  await page.getByRole('button', { name: '充值' }).click()
  await page.getByRole('dialog').getByText('请联系开发者 微信：').waitFor()
  await page.screenshot({ path: path.join(out, 'topup-dialog-desktop.png') })
  await page.keyboard.press('Escape')
  assert.equal(await page.getByRole('dialog').count(), 0)

  // Model comparison.
  await page.goto(`${server.origin}/models.html`)
  await page.getByRole('checkbox', { name: '对比' }).first().waitFor()
  for (const box of (await page.getByRole('checkbox', { name: '对比' }).all()).slice(0, 2)) await box.check()
  await page.getByRole('button', { name: '开始对比' }).click()
  await page.getByRole('heading', { name: '模型对比' }).waitFor()
  await page.screenshot({ path: path.join(out, 'compare-desktop.png') })

  // Docs: an address with a broken hash still opens the page.
  await page.goto(`${server.origin}/docs.html#%E0`)
  await page.getByRole('heading', { name: '零基础 API 快速入门' }).waitFor()

  // Docs: search and language.
  await page.goto(`${server.origin}/docs.html`)
  await page.getByRole('searchbox').fill('Claude Code')
  await page.locator('mark').first().waitFor()
  await page.getByRole('button', { name: 'English' }).click()
  await page.getByRole('heading', { name: 'Documentation' }).waitFor()
  await page.context().close()

  const light = await open('desktop', false, 'light')
  await light.goto(server.origin, { waitUntil: 'networkidle' })
  await light.screenshot({ path: path.join(out, 'home-light-desktop.png') })
  await light.context().close()
}

/** Every string in the page's JavaScript heap, after garbage collection. */
async function heap(page) {
  const session = await page.context().newCDPSession(page)
  const chunks = []
  session.on('HeapProfiler.addHeapSnapshotChunk', ({ chunk }) => chunks.push(chunk))
  await session.send('HeapProfiler.collectGarbage')
  await session.send('HeapProfiler.takeHeapSnapshot')
  await session.detach()
  return JSON.parse(chunks.join('')).strings.join('\n')
}

async function playground() {
  const page = await open('desktop', true)
  const [first, second] = keys
  await page.goto(`${server.origin}/playground.html`)
  const keySelect = page.getByRole('combobox', { name: '密钥' })
  await keySelect.waitFor()
  assert.ok(!server.requests.some((url) => url.startsWith('/api/v1/keys/') || url.startsWith('/v1/')), 'a key was used before it was chosen')
  const listed = await heap(page)
  assert.ok(listed.includes(first.name), 'the heap snapshot does not show the page state')
  for (const { key } of keys) assert.ok(!listed.includes(key), 'a key from the list stayed in memory')

  const choose = async ({ id }) => {
    await keySelect.selectOption(String(id))
    await page.getByRole('option', { name: 'claude-opus-5-5' }).waitFor({ state: 'attached' })
  }
  await choose(first)
  await page.getByRole('textbox', { name: '消息' }).fill('<b>你好</b>')
  await page.keyboard.press('Enter')
  await page.getByText(REPLY, { exact: true }).waitFor()
  await page.getByRole('button', { name: '发送' }).waitFor()
  assert.equal(await page.locator('.chatLog').locator('a, img, b, strong').count(), 0, 'markup was rendered')
  const visible = await page.evaluate(() => document.documentElement.outerHTML + JSON.stringify(localStorage) + JSON.stringify(sessionStorage) + document.cookie + location.href)
  assert.ok(!visible.includes('sk-fixture'), 'a key is on the page or in storage')
  await page.screenshot({ path: path.join(out, 'playground-chat-desktop.png') })

  await choose(second)
  const switched = await heap(page)
  assert.ok(switched.includes(second.key), 'the selected key should be in memory')
  assert.ok(!switched.includes(first.key), 'the previous key stayed in memory')
  await page.context().close()
}

/** States that need a different server answer, so they run after everything else. */
async function states() {
  const page = await open('mobile', true)
  server.state.keys = []
  await page.goto(`${server.origin}/playground.html`)
  await page.getByRole('link', { name: '去创建密钥' }).waitFor()
  await page.screenshot({ path: path.join(out, 'playground-no-key-mobile.png') })
  await page.getByRole('button', { name: '导航菜单' }).click()
  await page.getByRole('link', { name: '文档' }).first().waitFor()
  await page.screenshot({ path: path.join(out, 'menu-mobile.png') })
  const before = problems.length
  for (const [status, text] of [[404, '暂未开放'], [401, '去登录'], [500, '重试']]) {
    server.state.plazaStatus = status
    await page.goto(`${server.origin}/models.html`)
    await page.locator('.state', { hasText: text }).waitFor()
  }
  // Chrome logs each failed response as a console error; those are expected here.
  problems.splice(before, problems.length, ...problems.slice(before).filter((problem) => !problem.includes('Failed to load resource')))
  await page.context().close()
}

try {
  await playground()
  await Promise.all([shoot('desktop', false), shoot('desktop', true), shoot('mobile', false), shoot('mobile', true), interactions()])
  await states()
  assert.deepEqual(problems, [])
  console.log(`ok, screenshots in ${out}`)
} finally {
  await browser.close()
  server.close()
}
