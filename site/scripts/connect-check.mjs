// Tests /desktop-connect/ in installed Chrome, headless, inside a page shaped
// like the sub2api console, with the response headers from docs/SITE-DEPLOY.md
// and a stand-in for the desktop client's callback listener.
//
//   npm run build && npm run connect-check [-- <screenshot directory>]
import assert from 'node:assert/strict'
import { mkdirSync, readFileSync } from 'node:fs'
import http from 'node:http'
import path from 'node:path'
import { chromium } from 'playwright'
import { fixtureKey, startServer, TOKEN, user } from './fixture-server.mjs'

const out = process.argv[2]
if (out) mkdirSync(out, { recursive: true })

const note = readFileSync(new URL('../../docs/SITE-DEPLOY.md', import.meta.url), 'utf8')
const block = /location \^~ \/desktop-connect\/ \{([\s\S]*?)\n\}/.exec(note)[1]
const HEADERS = Object.fromEntries([...block.matchAll(/add_header (\S+) "([^"]+)"/g)].map((match) => [match[1], match[2]]))
assert.equal(Object.keys(HEADERS).length, 4)

const received = []
const client = http.createServer(async (request, response) => {
  let body = ''
  for await (const chunk of request) body += chunk
  if (request.url === '/callback') received.push({ method: request.method, headers: request.headers, body })
  response.writeHead(200, { 'content-type': 'text/html' }).end('<h1>client</h1>')
})
await new Promise((resolve) => client.listen(0, '127.0.0.1', resolve))
const port = client.address().port
const STATE = 'S'.repeat(43)

const server = await startServer({
  groups: [{ id: 1, name: 'other', platform: 'anthropic' }, { id: 4, name: 'fluxgate-anthropic', platform: 'anthropic' }],
  headers: (pathname) => (pathname.startsWith('/desktop-connect/') ? HEADERS : {}),
})
const browser = await chromium.launch({ channel: 'chrome', headless: true })

/** Opens the page the way CustomPageView.vue embeds it. */
async function open({ query = `fg_v=1&fg_port=${port}&fg_state=${STATE}`, embedder = server.origin, top = false } = {}) {
  const page = await (await browser.newContext({ viewport: { width: 900, height: 620 }, locale: 'zh-CN' })).newPage()
  page.setDefaultTimeout(8000)
  const log = []
  page.on('console', (message) => log.push(message.text()))
  page.on('pageerror', (error) => log.push(String(error)))
  const referers = []
  page.on('request', async (request) => referers.push((await request.allHeaders()).referer ?? ''))
  const outer = `${embedder}/custom/desktop?${query}`
  const inner = new URL('/desktop-connect/', server.origin)
  for (const [name, value] of Object.entries({ user_id: user.id, token: TOKEN, theme: 'dark', lang: 'zh', ui_mode: 'embedded', src_host: embedder, src_url: outer })) {
    inner.searchParams.set(name, value)
  }
  if (top) {
    await page.goto(inner.href)
    return { page, frame: page.mainFrame(), log, referers }
  }
  await page.route(`${embedder}/custom/**`, (route) =>
    route.fulfill({ contentType: 'text/html', body: `<body style="margin:0"><iframe style="width:100%;height:600px;border:0" src="${inner.href.replaceAll('&', '&amp;')}"></iframe>` }),
  )
  await page.goto(outer)
  return { page, frame: page.frames()[1], log, referers }
}
const button = (frame) => frame.getByRole('button', { name: '连接桌面端' })
const keyCalls = () => server.requests.filter((request) => /keys|groups/.test(request.path))

async function connects(keys, expectedId, screenshot) {
  server.state.keys = keys
  server.requests.length = received.length = 0
  const { page, frame, log, referers } = await open()
  await button(frame).waitFor()
  await frame.getByText('f***@example.com').waitFor()
  assert.ok(!frame.url().includes('?'), 'the token stays in the address')
  assert.deepEqual(keyCalls(), [], 'no key request before the click')
  if (out && screenshot) await page.screenshot({ path: path.join(out, screenshot) })

  // A scripted click must not hand out the key.
  await button(frame).evaluate((element) => element.click())
  await page.waitForTimeout(200)
  assert.deepEqual([keyCalls(), received], [[], []], 'a scripted click did something')

  await button(frame).click()
  await page.waitForURL(`http://127.0.0.1:${port}/callback`)
  assert.equal(received.length, 1)
  const { method, headers, body } = received[0]
  assert.equal(method, 'POST')
  assert.equal(headers.origin, server.origin)
  assert.equal(headers['content-type'], 'application/x-www-form-urlencoded')
  assert.deepEqual(Object.fromEntries(new URLSearchParams(body)), {
    v: '1', state: STATE, key: fixtureKey.key, key_id: String(expectedId), user_id: String(user.id), email: user.email,
  })
  assert.ok(!JSON.stringify([log, page.url(), referers]).match(/sk-fixture/), 'the key leaked')
  // The embedding page's own request aside, no Referer may carry the token.
  assert.ok(!referers.some((referer) => referer.includes(TOKEN)), 'the token leaked in a Referer')
  assert.deepEqual(log, [])
  await page.context().close()
}

async function refuses(name, options, text) {
  server.requests.length = received.length = 0
  const { page, frame } = await open(options)
  await frame.getByText(text).waitFor()
  assert.equal(await button(frame).count(), 0, `${name}: button shown`)
  assert.deepEqual([keyCalls(), received], [[], []], name)
  await page.context().close()
}

try {
  const key = { ...fixtureKey, name: 'Fluxgate Agent' }
  await connects([key], key.id, 'desktop-connect.png')
  assert.ok(!server.requests.some((request) => request.method === 'POST'))
  await connects([], 12)
  assert.deepEqual(server.requests.find((request) => request.method === 'POST').body, { name: 'Fluxgate Agent', group_id: 4 })

  await refuses('from the menu', { query: '' }, '请从桌面客户端发起连接')
  await refuses('bad port', { query: `fg_v=1&fg_port=80&fg_state=${STATE}` }, '连接参数不正确')
  await refuses('new version', { query: `fg_v=2&fg_port=${port}&fg_state=${STATE}` }, '请升级')
  await refuses('not embedded', { top: true }, '请从桌面客户端发起连接')

  // Another site cannot frame the page at all.
  const { page, frame } = await open({ embedder: 'http://other.test' })
  await page.waitForTimeout(500)
  assert.equal(await button(frame).count().catch(() => 0), 0)
  await page.context().close()

  // A disabled key is reported and nothing is sent.
  server.state.keys = [{ ...key, status: 'disabled' }]
  received.length = 0
  const disabled = await open()
  await button(disabled.frame).click()
  await disabled.frame.getByRole('link', { name: '打开 API 密钥页' }).waitFor()
  assert.equal(received.length, 0)
  if (out) await disabled.page.screenshot({ path: path.join(out, 'desktop-connect-disabled-key.png') })
  console.log('ok')
} finally {
  await browser.close()
  server.close()
  client.close()
}
