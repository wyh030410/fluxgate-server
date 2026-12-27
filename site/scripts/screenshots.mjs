// Drives the built site in headless Chrome (Playwright's Chromium in CI) against fixture data:
// checks each page's main path and saves screenshots.
//
//   npm run build && npm run screenshots -- <output directory>
import assert from 'node:assert/strict'
import { mkdirSync, readdirSync, readFileSync } from 'node:fs'
import path from 'node:path'
import { chromium } from 'playwright'
import { ICONS } from '../src/components/icons.ts'
import { formatCny } from '../src/lib/plaza.ts'
import { CNY_PER_USD } from '../src/lib/price.ts'
import { BAD_CLIENTS, CLIENT } from '../test/client-fixtures.ts'
import { keys, launchPlaza, REPLY, startServer, TOKEN, user } from './fixture-server.mjs'

const out = process.argv[2]
if (!out) throw new Error('usage: npm run screenshots -- <output directory>')
mkdirSync(out, { recursive: true })

const SIZES = { desktop: { width: 1440, height: 900 }, mobile: { width: 390, height: 844 } }
const PHONE = 'Mozilla/5.0 (Linux; Android 15; Pixel 9) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Mobile Safari/537.36'
const WINDOWS = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36'
const MAC = WINDOWS.replace('Windows NT 10.0; Win64; x64', 'Macintosh; Intel Mac OS X 10_15_7')
const CLIENT_HREF = `/client/${CLIENT.file}`
const WECHAT = 'wyh17808353591'
const message = (email = '____') => `你好，我要给 Fluxgate 充值。登录邮箱：${email}，金额：____ 元。`
const PAGES = {
  home: ['/', 'Claude Code'],
  models: ['/models.html', 'Claude Opus 5.5'],
  docs: ['/docs.html', '快速入门'],
  'docs-en': ['/docs.html#en-start', 'Get started'],
  playground: ['/playground.html', '操练场'],
}

// While the sold group accepts Claude Code only, the playground shows a notice instead of the chat.
const playgroundClosed = readFileSync(new URL('../src/pages/playground.tsx', import.meta.url), 'utf8').includes('CLAUDE_CODE_ONLY: boolean = true')

const server = await startServer()
const browser = await chromium.launch({ channel: process.env.CI ? undefined : 'chrome', headless: true })
const problems = []

async function open(size, signedIn, theme, agent = size === 'mobile' ? PHONE : WINDOWS) {
  const context = await browser.newContext({ viewport: SIZES[size], reducedMotion: 'reduce', locale: 'zh-CN', userAgent: agent, permissions: ['clipboard-read', 'clipboard-write'] })
  await context.addInitScript(([token, value]) => {
    if (token) localStorage.setItem('auth_token', token)
    if (value) localStorage.setItem('theme', value)
    // The computer that runs this may have a touch screen.
    Object.defineProperty(Navigator.prototype, 'maxTouchPoints', { value: /Mobile/.test(navigator.userAgent) ? 5 : 0 })
  }, [signedIn ? TOKEN : '', theme ?? ''])
  context.setDefaultTimeout(8000)
  const page = await context.newPage()
  page.on('pageerror', (error) => problems.push(`${page.url()}: ${error}`))
  page.on('console', (message) => {
    // Chrome logs the 404 that means no client is published.
    const unpublished = !server.state.client && message.location().url === `${server.origin}/client/latest.json`
    if (message.type() === 'error' && !unpublished) problems.push(`${page.url()}: ${message.text()}`)
  })
  page.on('request', (request) => {
    if (!request.url().startsWith(server.origin)) problems.push(`request to another host: ${request.url()}`)
  })
  return page
}

const clipboard = (page) => page.evaluate(() => navigator.clipboard.readText())
let loads = 0
/** An address with a hash, loaded again: the query is new each time. */
const fresh = (pathname, hash = '') => `${server.origin}${pathname}?load=${++loads}${hash}`
const fits = async (page, what) => assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `${what} is wider than the screen`)

/** The open top-up window: both values can be copied, with `email` filled in. */
async function checkTopUp(page, email, [copyId, copyMessage, rate] = ['复制微信号', '复制这句话', `${10 * CNY_PER_USD} 元 = 10 美元余额。`]) {
  const dialog = page.getByRole('dialog')
  await dialog.getByText(rate).waitFor()
  await dialog.getByRole('button', { name: copyId }).click()
  assert.equal(await clipboard(page), WECHAT)
  await dialog.getByRole('button', { name: copyMessage }).click()
  assert.equal(await clipboard(page), message(email))
  assert.ok((await dialog.innerText()).includes(message(email)), 'the message is not shown as text')
  assert.equal(await dialog.locator('b b, i, img').count(), 0, 'markup from the address was rendered')
  assert.ok(await dialog.evaluate((element) => element.scrollWidth <= element.clientWidth), 'the top-up window is too narrow')
  // Without the clipboard, the text is selected.
  await page.evaluate(() => { navigator.clipboard.writeText = () => Promise.reject(new Error('blocked')) })
  await dialog.locator('li button').last().click()
  await page.waitForFunction((text) => getSelection().toString() === text, message(email))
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
    await page.evaluate(() => scrollTo(0, 0)) // the English docs open at a heading
    await page.screenshot({ path: path.join(out, `${name}-${who}-${size}.png`), fullPage: true })
  }
  await page.context().close()
}

/**
 * Follows every link on the site, as a guest and signed in, in both languages. Each must lead to a page and
 * heading that exist, or to a route of the sub2api console. No client is published here, so none may offer one.
 */
async function crawl() {
  // Never allowed, with or without a published client.
  const RETIRED = /\/downloads?\/|#download|fluxgate:|oauth\/desktop|desktop\/token/i
  // The build may contain the pattern that checks the file name, but no name or version.
  const BUILT = new RegExp(`${RETIRED.source}|setup-[0-9]|\\.exe["'\`]`, 'i')
  const OFFER = new RegExp(`${RETIRED.source}|/client/|\\.exe\\b|sha256sums`, 'i')
  const dist = new URL('../dist/', import.meta.url)
  for (const name of readdirSync(dist, { recursive: true }).filter((file) => /\.(html|js|css)$/.test(file))) {
    const match = BUILT.exec(readFileSync(new URL(name.replaceAll('\\', '/'), dist), 'utf8'))
    assert.equal(match, null, `${name} contains ${match?.[0]}`)
  }
  const router = readFileSync(new URL('../../src/sub2api/frontend/src/router/index.ts', import.meta.url), 'utf8')
  const routes = new Set([...router.matchAll(/^\s*path: '(\/[^']*)'/gm)].map((match) => match[1]))
  const external = new Set()
  const consoleLinks = new Set()
  const visited = new Set()
  for (const signedIn of [false, true]) {
    const page = await open('desktop', signedIn)
    const queue = Object.values(PAGES).map(([url]) => url)
    const seen = new Set(queue)
    for (const url of queue) {
      const { pathname, hash } = new URL(url, server.origin)
      // The query is new each time: going from one hash to another would not load the page again.
      const response = await page.goto(`${server.origin}${pathname}?crawl=${seen.size}-${queue.indexOf(url)}${hash}`, { waitUntil: 'networkidle' })
      assert.equal(response.status(), 200, url)
      await page.locator('h1').first().waitFor()
      if (hash) assert.equal(await page.locator(`[id="${hash.slice(1)}"]`).count(), 1, `${url}: no such heading`)
      visited.add(url)
      const links = await page.locator('a, area').evaluateAll((all) => all.map((link) => ({ href: link.getAttribute('href'), url: link.href, download: link.hasAttribute('download') })))
      assert.ok(links.length > 5, `${url}: no links found`)
      for (const link of links) {
        const where = `${url} -> ${link.href}`
        assert.ok(link.href && !link.download && !OFFER.test(link.href), where)
        const target = new URL(link.url)
        assert.match(target.protocol, /^https?:$/, where)
        if (target.origin !== server.origin) external.add(target.href)
        else if (Object.values(PAGES).some(([known]) => known === target.pathname)) {
          const next = target.pathname + target.hash
          if (!seen.has(next)) queue.push(next)
          seen.add(next)
        } else {
          const route = target.pathname.replace(/^\/legal\/(terms|privacy)$/, '/legal/:documentId')
          assert.ok(routes.has(route), `broken link: ${where}`)
          consoleLinks.add(target.pathname)
        }
      }
      assert.equal(pathname, new URL(page.url()).pathname, `${url} leads to another page`)
    }
    await page.context().close()
  }
  console.log(`crawl: ${visited.size} addresses opened; console: ${[...consoleLinks].sort().join(' ')}; external: ${[...external].join(' ')}`)
}

async function interactions() {
  const page = await open('desktop', true)
  // Top-up shows the contact dialog, not a payment page.
  await page.goto(server.origin, { waitUntil: 'networkidle' })
  await page.locator('.menu summary').click()
  await page.getByRole('button', { name: '充值' }).click()
  await checkTopUp(page, user.email)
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
  await page.getByRole('heading', { name: '快速入门' }).waitFor()

  // Docs: search and language.
  await page.goto(`${server.origin}/docs.html`)
  await page.getByRole('searchbox').fill('Claude Code')
  await page.locator('mark').first().waitFor()
  await page.getByRole('button', { name: 'English' }).click()
  await page.getByRole('heading', { name: 'Documentation' }).waitFor()
  await page.context().close()

  // The pet answers a click, can be dragged and falls back, and stays hidden once it is sent away.
  const visitor = await open('desktop', false)
  await visitor.goto(server.origin, { waitUntil: 'networkidle' })
  const pet = visitor.locator('.pet')
  const start = await pet.boundingBox()
  assert.equal((await visitor.locator('.petSprite').boundingBox()).height, start.height)
  await visitor.mouse.move(start.x + 60, start.y + 90)
  await visitor.mouse.down()
  await visitor.mouse.up()
  await visitor.locator('.petLine').waitFor()
  await visitor.screenshot({ path: path.join(out, 'pet-desktop.png') })
  await visitor.mouse.down()
  await visitor.mouse.move(start.x - 240, start.y - 210, { steps: 5 })
  const lifted = await pet.boundingBox()
  assert.ok(lifted.y < start.y - 250 && lifted.x < start.x - 250, 'the pet was not lifted')
  await visitor.mouse.up()
  await visitor.waitForFunction((y) => Math.abs(document.querySelector('.pet').getBoundingClientRect().y - y) < 1, start.y)
  // What it says stays inside the window at the left edge too.
  const dropped = await pet.boundingBox()
  await visitor.mouse.move(dropped.x + 60, dropped.y + 90)
  await visitor.mouse.down()
  await visitor.mouse.move(0, dropped.y + 90, { steps: 5 })
  await visitor.mouse.up()
  await visitor.waitForFunction(() => document.querySelector('.petSprite').dataset.mood === 'idle')
  await visitor.mouse.click(60, start.y + 90)
  assert.ok((await visitor.locator('.petLine').boundingBox()).x >= 0, 'the speech bubble is cut off')
  await visitor.getByRole('button', { name: '隐藏桌宠' }).click()
  await visitor.reload({ waitUntil: 'networkidle' })
  assert.equal(await pet.count(), 0)
  await visitor.getByRole('button', { name: '叫出桌宠' }).click()
  await pet.waitFor()

  // Dark only: the console follows unless the visitor has chosen a theme there, which is left alone.
  const background = (page) => page.evaluate(() => [localStorage.getItem('theme'), getComputedStyle(document.body).backgroundColor])
  assert.deepEqual(await background(visitor), ['dark', 'rgb(26, 25, 23)'])
  const chosen = await open('desktop', false, 'light')
  await chosen.goto(server.origin, { waitUntil: 'networkidle' })
  assert.deepEqual(await background(chosen), ['light', 'rgb(26, 25, 23)'])
  await chosen.context().close()

  // The featured models: a price only for one that is on sale.
  const launch = server.state.plaza
  server.state.plaza = launchPlaza(0.3)
  const featured = await open('desktop', false)
  for (const url of ['/', '/models.html']) {
    await featured.goto(server.origin + url, { waitUntil: 'networkidle' })
    for (const text of await featured.locator('.featuredCard').allInnerTexts()) assert.ok(text.includes('$') && text.includes('官方价三折') && !text.includes('暂未上架'), text)
    assert.equal(await featured.locator('.bars').count(), 5)
  }
  assert.match(await featured.locator('.offer').first().innerText(), /^Claude Opus 5\.6/)
  await featured.getByRole('searchbox').fill('opus 5.6')
  assert.equal(await featured.locator('.offer').count(), 1)
  const models = server.state.plaza.data.groups[0].models
  models.splice(models.findIndex(({ name }) => name === 'claude-fable-5-2'), 1)
  await featured.goto(server.origin, { waitUntil: 'networkidle' })
  const missing = await featured.locator('.featuredCard.fable').innerText()
  assert.ok(missing.includes('暂未上架') && !missing.includes('$'), missing)
  await featured.goto(`${server.origin}/models.html`, { waitUntil: 'networkidle' })
  await featured.getByRole('searchbox').fill('no such model')
  const mascot = await featured.locator('.state .mascot').boundingBox()
  assert.deepEqual([mascot.width, mascot.height], [60, 74])
  await featured.context().close()
  server.state.plaza = launch
  await visitor.context().close()

  // All pixel art is found, and the icons are the ones of icons.png.
  const art = await open('desktop', false)
  await art.goto(server.origin, { waitUntil: 'networkidle' })
  const pictures = await art.evaluate(async () => {
    const load = async (element) => {
      const image = new Image()
      image.src = getComputedStyle(element).backgroundImage.slice(5, -2)
      await image.decode()
      return [image.naturalWidth, image.naturalHeight]
    }
    return Promise.all(['.town', '.train', '.cloud.one', '.cloud.two', '.icon', '.siteFooter', '.fable .scene', '.opus .scene', '.sonnet .scene'].map((name) => load(document.querySelector(name))))
  })
  assert.deepEqual(pictures, [[720, 84], [98, 19], [62, 20], [36, 20], [24 * ICONS.length, 24], [960, 110], [220, 80], [220, 80], [220, 80]])
  await art.context().close()

  // With normal motion, everything on the home page appears while scrolling, and a focused control at once.
  const moving = await browser.newContext({ viewport: SIZES.desktop, reducedMotion: 'no-preference' })
  const home = await moving.newPage()
  await home.goto(server.origin, { waitUntil: 'networkidle' })
  await home.locator('.faq summary').first().focus()
  assert.equal(await home.locator('.faq details').first().evaluate((element) => getComputedStyle(element).opacity), '1')
  for (let y = 0; y < await home.evaluate(() => document.documentElement.scrollHeight); y += 500) {
    await home.evaluate((top) => scrollTo({ top, behavior: 'instant' }), y)
    await home.waitForTimeout(120)
  }
  await home.waitForFunction(() => !document.querySelector('.reveal:not(.revealed)'))
  await moving.close()
}

/**
 * The strings in the page's JavaScript heap after garbage collection.
 * `holders(text)` lists every reference to a string containing `text`. Copying a
 * string in JavaScript only adds a reference, so counting strings would miss it.
 */
async function heap(page) {
  const session = await page.context().newCDPSession(page)
  const chunks = []
  session.on('HeapProfiler.addHeapSnapshotChunk', ({ chunk }) => chunks.push(chunk))
  await session.send('HeapProfiler.collectGarbage')
  await session.send('HeapProfiler.takeHeapSnapshot')
  await session.detach()
  const { snapshot, nodes, edges, strings } = JSON.parse(chunks.join(''))
  const { node_fields, node_types, edge_fields, edge_types } = snapshot.meta
  const holders = (text) => {
    const found = []
    let edge = 0
    for (let node = 0; node < nodes.length; node += node_fields.length) {
      const field = (name) => nodes[node + node_fields.indexOf(name)]
      for (let left = field('edge_count'); left > 0; left--, edge += edge_fields.length) {
        const target = edges[edge + edge_fields.indexOf('to_node')]
        if (!strings[nodes[target + node_fields.indexOf('name')]].includes(text)) continue
        const type = edge_types[0][edges[edge + edge_fields.indexOf('type')]]
        const name = edges[edge + edge_fields.indexOf('name_or_index')]
        found.push(`${node_types[0][field('type')]} ${strings[field('name')].slice(0, 40)} -${type}-> ${['element', 'hidden'].includes(type) ? name : strings[name]}`)
      }
    }
    return found
  }
  return { includes: (text) => strings.some((string) => string.includes(text)), holders }
}

/** The selected key is referenced once, by the ref in playground.tsx: not by React state or anything else. */
const onlySelected = (holders) => {
  assert.equal(holders.length, 1, `the selected key is held by: ${holders.join('; ') || 'nothing'}`)
  assert.match(holders[0], /-> current$/)
}

async function playground() {
  const page = await open('desktop', true)
  if (playgroundClosed) {
    await page.goto(`${server.origin}/playground.html`, { waitUntil: 'networkidle' })
    await page.getByText('操练场已停用').waitFor()
    assert.equal(await page.locator('textarea, select').count(), 0)
    assert.ok(!server.requests.some((url) => url.startsWith('/api/v1/keys') || url.startsWith('/v1/')), 'the closed playground read keys')
    await page.context().close()
    return
  }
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

  onlySelected((await heap(page)).holders(first.key))

  // Failed replies: none is sent again by itself. The second charge is only mentioned
  // when text arrived or the outcome is unknown, and there is no retry without balance.
  const sent = () => server.requests.filter((url) => url === '/v1/chat/completions').length
  const before = sent()
  const CHARGE = '重试会重新发送这条消息，并重新计费。'
  const failures = [
    ['cut', ['你好', '连接中断，回复可能不完整。', CHARGE], [], true],
    ['errorFirst', ['请求失败：Concurrency limit exceeded for <b>user</b>'], ['计费', '不完整', '没有返回文字'], true],
    ['errorAfterText', ['你好', '回复中断，内容不完整。', '请求失败：upstream stream disconnected', CHARGE], [], true],
    ['reset', ['你好', '回复中断，内容不完整。', '请求失败：网络连接失败', CHARGE], [], true],
    ['noBalance', ['余额不足或额度暂时不够，请稍后再试。仍不行时，充值请联系开发者 微信：'], ['计费', '不完整', '没有返回文字', '中断'], false],
  ]
  for (const [failure, shown, absent, retry] of failures) {
    server.state.failure = failure
    await page.getByRole('textbox', { name: '消息' }).fill(`再说一次 ${failure}`)
    await page.keyboard.press('Enter')
    const turn = page.locator('.turn', { hasText: `再说一次 ${failure}` })
    await turn.getByText(shown.at(-1)).waitFor()
    const text = await turn.innerText()
    for (const part of shown) assert.ok(text.includes(part), `${failure}: "${part}" is missing in ${text}`)
    for (const part of absent) assert.ok(!text.includes(part), `${failure}: "${part}" is shown in ${text}`)
    assert.equal(await turn.getByRole('button', { name: '重试' }).count(), retry ? 1 : 0, failure)
    await page.screenshot({ path: path.join(out, `playground-${failure}-desktop.png`) })
  }
  // Leave time for an automatic retry to show up.
  await page.waitForTimeout(1500)
  assert.equal(sent(), before + failures.length, 'a failed message was sent again')
  server.state.failure = null
  // Chrome logs the broken connection of the 'reset' case.
  problems.splice(0, problems.length, ...problems.filter((problem) => !problem.includes('ERR_INCOMPLETE_CHUNKED_ENCODING')))

  await choose(second)
  const switched = await heap(page)
  onlySelected(switched.holders(second.key))
  assert.ok(!switched.includes(first.key), 'the previous key stayed in memory')
  await page.context().close()
}

/** The discount and the yuan prices, on every page that names a price. */
async function prices() {
  const open390 = async (url) => {
    const page = await open('mobile', false)
    await page.goto(server.origin + url, { waitUntil: 'networkidle' })
    return page
  }
  const cards = async (page) => {
    await page.locator('.offer').first().waitFor()
    return page.locator('.offer').allInnerTexts()
  }

  for (const [rate, zh, en] of [[0.3, '官方价三折', '30% of official price'], [0.275, '官方价2.75 折', '27.5% of official price']]) {
    server.state.plaza = launchPlaza(rate)
    await Promise.all(['desktop', 'mobile'].map(async (size) => {
      const page = await open(size, true)
      const save = (name, options) => page.screenshot({ path: path.join(out, `price-${rate}-${name}-${size}.png`), ...options })
      const fits = async (name) => assert.ok(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `${name} ${size} is wider than the screen`)
      const description = () => page.locator('meta[name="description"]').getAttribute('content')

      await page.goto(`${server.origin}/models.html`, { waitUntil: 'networkidle' })
      for (const card of await cards(page)) assert.ok(card.includes(zh), card)
      // Haiku 4.5: official input price $1.
      const haiku = page.locator('.offer', { hasText: 'Claude Haiku 4.5' })
      assert.ok((await haiku.innerText()).includes(formatCny(rate)), 'no yuan price')
      await page.locator('.plazaDiscount', { hasText: zh }).getByText(formatCny(10 * rate)).waitFor()
      assert.ok((await description()).includes(zh))
      await fits('models')
      await save('models', { fullPage: true })
      for (const card of [page.locator('.offer').first(), haiku]) await card.getByRole('checkbox', { name: '加入对比' }).check()
      await page.getByRole('button', { name: '开始对比' }).click()
      assert.equal(await page.locator('.compare td', { hasText: zh }).count(), 2)
      assert.ok((await page.locator('.compare').innerText()).includes(formatCny(rate)))
      await save('compare')
      await page.locator('.compare tr', { hasText: '折扣' }).scrollIntoViewIfNeeded()
      await save('compare-end')

      await page.goto(server.origin, { waitUntil: 'networkidle' })
      await page.locator('.heroDiscount', { hasText: zh }).getByText(`按 1 美元余额 = ${CNY_PER_USD} 元人民币折算`).waitFor()
      assert.ok((await description()).includes(zh))
      await fits('home')
      await save('home')
      await page.getByText('怎么计费？').click()
      await page.locator('#faq').getByText(zh).waitFor()
      await page.locator('#faq').scrollIntoViewIfNeeded()
      await save('home-faq')
      await page.locator('.menu summary').click()
      await page.getByRole('button', { name: '充值' }).click()
      await page.getByRole('dialog').getByText(`${10 * CNY_PER_USD} 元 = 10 美元余额。`).waitFor()
      await save('topup')

      for (const [id, discount, yuan] of [['billing', zh, `按 1 美元余额 = ${CNY_PER_USD} 元人民币折算`], ['en-billing', en, `US$1 of balance = ${CNY_PER_USD} yuan`]]) {
        await page.goto(`${server.origin}/docs.html#${id}`, { waitUntil: 'networkidle' })
        const section = page.locator('.docsBody section', { has: page.locator(`#${id}`) })
        await section.getByText(discount).waitFor()
        await section.getByText(yuan).waitFor()
        assert.ok(!(await page.locator('.docsBody').innerText()).includes('{{'), 'a placeholder is left in the docs')
        await section.scrollIntoViewIfNeeded()
        await save(`docs-${id}`)
      }
      await page.context().close()
    }))
  }

  // No official price for one model: its card shows prices only, and no page speaks for all models.
  server.state.plaza = launchPlaza(0.3)
  server.state.plaza.data.groups[0].models[0].official_pricing = null
  let page = await open390('/models.html')
  let texts = await cards(page)
  const changed = server.state.plaza.data.groups[0].models[0].name
  assert.equal(texts.filter((text) => !text.includes('官方')).length, 1)
  for (const text of texts) assert.equal(text.includes('官方价三折'), !text.includes(changed), text)
  assert.equal(await page.locator('.plazaDiscount').count(), 0)
  await page.screenshot({ path: path.join(out, 'price-no-official-mobile.png') })
  await page.context().close()

  // Not below the official price: prices only, on every page.
  for (const rate of [1, 1.2]) {
    server.state.plaza = launchPlaza(rate)
    page = await open390('/models.html')
    texts = await cards(page)
    for (const text of texts) assert.ok(text.includes('$') && !/官方|折/.test(text), text)
    await page.screenshot({ path: path.join(out, `price-${rate}-mobile.png`) })
    await page.goto(server.origin, { waitUntil: 'networkidle' })
    assert.equal(await page.locator('.heroDiscount').count(), 0)
    await page.context().close()
  }
}

/** The download entry: shown for a valid manifest only, with an address the site builds itself. */
async function client() {
  const TITLE = { home: 'Windows 客户端', docs: 'Windows 客户端', 'docs-en': 'Windows client' }
  const SEEN = {
    zh: ['Windows 10 / 11（64 位），约 252 MB', '浏览器提醒时，选「保留」。', '更多信息', '仍要运行', '点「登录 / 注册」', '还没有代码签名'],
    en: ['Windows 10 / 11 (64-bit), about 252 MB', 'choose Keep.', 'More info', 'Run anyway', '"Log in or sign up"', 'not code-signed yet'],
  }
  const offers = (page) => page.locator('a').evaluateAll((all) => all.map((link) => link.getAttribute('href')).filter((href) => /client\/|\.exe|sha256sums|other\.example/i.test(href)))
  let visits = 0
  const visit = async (page, name) => {
    // Playwright never counts a request with a blocked redirect as finished, so the page does not become idle.
    const blocked = server.state.client?.redirect
    const answered = blocked ? page.waitForEvent('requestfailed') : page.waitForResponse(`${server.origin}/client/latest.json`)
    // The query is new each time: the same address with a hash would not load the page again.
    const { pathname, hash } = new URL(PAGES[name][0], server.origin)
    await page.goto(`${server.origin}${pathname}?visit=${visits++}${hash}`, { waitUntil: blocked ? 'load' : 'networkidle' })
    await answered
    if (blocked) await page.waitForTimeout(500)
    await page.getByRole('heading', { name: PAGES[name][1] }).first().waitFor()
  }
  const absent = async (page, why) => {
    assert.deepEqual(await offers(page), [], why)
    assert.equal(await page.locator('.clientCard, #client, #en-client, a[href$="client"]').count(), 0, why)
    const text = await page.locator('body').innerText()
    assert.ok(!/客户端|Windows client|SHA-?256/i.test(text), why)
    if (await page.locator('.steps').count()) assert.ok((await page.locator('.steps').innerText()).includes('创建 API 密钥'), why)
  }

  const names = Object.keys(TITLE)
  const views = await Promise.all(Object.keys(SIZES).flatMap((size) => names.map(async (name) => ({ size, name, page: await open(size, false) }))))
  const save = ({ page, name, size }, state, options = { fullPage: true }) => page.screenshot({ path: path.join(out, `client-${state}-${name}-${size}.png`), ...options })

  server.state.client = null
  await Promise.all(views.map(async (view) => {
    await visit(view.page, view.name)
    await absent(view.page, `${view.name}: nothing published`)
    await view.page.evaluate(() => scrollTo(0, 0))
    await save(view, 'none')
  }))

  // The extra addresses must be ignored.
  server.state.client = { body: JSON.stringify({ ...CLIENT, url: 'https://other.example/a.exe', href: 'https://other.example/b.exe' }) }
  await Promise.all(views.map(async (view) => {
    const { page, name, size } = view
    await visit(page, name)
    const card = page.locator('section', { has: page.locator('.clientCard') })
    await card.getByRole('heading', { name: TITLE[name] }).waitFor()
    const phone = size === 'mobile'
    assert.deepEqual(await offers(page), phone ? [] : [...(name === 'home' ? [CLIENT_HREF] : []), CLIENT_HREF, '/client/SHA256SUMS.txt'], name)
    if (phone) {
      await card.getByText('fluxgate.tech', { exact: true }).waitFor()
      await card.locator('.copy').click()
      await card.getByText(name === 'docs-en' ? 'Copied' : '已复制', { exact: true }).waitFor()
      assert.equal(await clipboard(page), 'https://fluxgate.tech')
    }
    if (name === 'home') {
      const steps = await page.locator('#steps').innerText()
      for (const part of ['注册账号', '充值余额', '下载客户端', '登录并开始对话', '终端教程', 'Cherry Studio 等其他聊天软件不能用']) assert.ok(steps.includes(part), part)
      assert.equal(await page.locator('.steps > li').count(), 4)
    }
    const text = await card.innerText()
    for (const part of SEEN[name === 'docs-en' ? 'en' : 'zh']) assert.ok(text.includes(part), `${name}: "${part}" is missing in ${text}`)
    assert.doesNotMatch(text, /SHA-?256|Get-FileHash|API 密钥|API key/)
    assert.equal(await card.getByRole('status').innerText(), '', 'the download has not started')
    if (phone) assert.equal(await card.locator('details').count(), 0)
    await fits(page, `${name} ${size}`)
    await page.evaluate(() => scrollTo(0, 0))
    await save(view, 'published')
    await card.evaluate((element) => element.scrollIntoView())
    await save(view, 'published-entry', {})
    if (phone) return
    // The download starts, the page stays and shows what to do.
    await page.evaluate(() => scrollTo(0, 0))
    const file = page.waitForEvent('download')
    await page.locator(`a[href="${CLIENT_HREF}"]`).first().click()
    assert.equal(new URL((await file).url()).pathname, CLIENT_HREF)
    const status = card.getByRole('status')
    await status.getByText(name === 'docs-en' ? 'The download has started.' : '已开始下载。').waitFor()
    const { y } = await status.boundingBox()
    assert.ok(y > 0 && y < 600, `${name}: the next steps are not in view: ${y}`)
    await save(view, 'started', {})
    await card.locator('summary').click()
    const facts = await card.locator('details').innerText()
    for (const part of [CLIENT.version, CLIENT.date, CLIENT.sha256, '264,344,933', 'Get-FileHash']) assert.ok(facts.includes(part), `${name}: "${part}" is missing in ${facts}`)
    await fits(page, `${name} with the checksum`)
    await save(view, 'facts', {})
  }))

  // The hint on the model page leads to the entry, which only appears after its manifest has loaded.
  const hint = await open('desktop', false)
  await hint.goto(`${server.origin}/models.html`, { waitUntil: 'networkidle' })
  await hint.getByRole('link', { name: '使用 Windows 客户端' }).click()
  await hint.waitForFunction(() => document.querySelector('#client')?.getBoundingClientRect().top < 200)
  // English visitors of the console come here, whatever language the docs last had.
  await hint.goto(`${server.origin}/docs.html#en-client`, { waitUntil: 'networkidle' })
  await hint.waitForFunction(() => document.querySelector('#en-client')?.getBoundingClientRect().top < 200)
  await hint.context().close()

  // The first screen offers one step and one other way, for each kind of visitor.
  const COPY = '复制网址，到电脑上打开'
  for (const [who, size, signedIn, agent, expected] of [
    ['guest', 'desktop', false, WINDOWS, [['下载 Windows 版', CLIENT_HREF], ['注册账号', '/register']]],
    ['signed-in', 'desktop', true, WINDOWS, [['下载 Windows 版', CLIENT_HREF], ['进入控制台', '/dashboard']]],
    ['mac', 'desktop', false, MAC, [['注册账号', '/register'], ['终端教程', '/docs.html#claude-mac']]],
    ['guest', 'mobile', false, PHONE, [['注册账号', '/register'], [COPY, null]]],
    ['signed-in', 'mobile', true, PHONE, [['进入控制台', '/dashboard'], [COPY, null]]],
  ]) {
    const page = await open(size, signedIn, undefined, agent)
    await visit(page, 'home')
    const buttons = await page.locator('.hero .actions > *').evaluateAll((all) => all.map((button) => [button.textContent, button.getAttribute('href')]))
    assert.deepEqual(buttons, expected, `${who} ${size}`)
    if (size === 'mobile') {
      await page.getByRole('button', { name: COPY }).click()
      assert.equal(await clipboard(page), 'https://fluxgate.tech')
    }
    await page.screenshot({ path: path.join(out, `hero-${who}-${size}.png`) })
    await page.context().close()
  }
  const edge = await open('desktop', false, undefined, `${WINDOWS} Edg/143.0.0.0`)
  await visit(edge, 'home')
  assert.ok((await edge.locator('.installSteps').innerText()).startsWith('浏览器拦住时：点文件旁边的「…」→「保留」→「显示更多」→「仍然保留」。'))
  // The buttons are in their place before the answers about the client and the prices are there.
  const plaza = server.state.plaza
  server.state.plaza = launchPlaza(0.3)
  const release = Promise.withResolvers()
  await edge.route(/latest\.json|model-plaza/, (route) => release.promise.then(() => route.continue()))
  await edge.goto(server.origin, { waitUntil: 'load' })
  const main = edge.locator('.hero .actions .primary')
  await edge.getByRole('link', { name: '直接登录' }).waitFor()
  assert.equal(await main.innerText(), '注册账号')
  const early = await main.boundingBox()
  release.resolve()
  await edge.locator('.hero').getByRole('link', { name: '下载 Windows 版' }).waitFor()
  await edge.locator('.heroDiscount strong').waitFor()
  const late = await main.boundingBox()
  assert.deepEqual([late.x, late.y], [early.x, early.y], 'the main button moved')
  server.state.plaza = plaza
  await edge.context().close()

  const before = problems.length
  const desktop = views.filter(({ size }) => size === 'desktop')
  for (const [why, answer] of Object.entries(BAD_CLIENTS)) {
    server.state.client = answer
    await Promise.all(desktop.map(async ({ page, name }) => {
      await visit(page, name)
      await absent(page, `${name}: ${why}`)
    }))
    console.log(`client manifest refused: ${why}`)
  }
  assert.deepEqual(server.redirected, [], 'the redirect to another origin was followed')
  // Chrome logs the server error and the blocked redirect.
  const expected = /Failed to load resource|\/client\/latest\.json|localhost:/
  problems.splice(before, problems.length, ...problems.slice(before).filter((problem) => !expected.test(problem)))
  await Promise.all(views.map(({ page }) => page.context().close()))
  server.state.client = null
}

/** The first steps and the links that console.js adds to the console, on a page with the parts of the console it looks for. */
async function consoleGuide() {
  const plain = server.state.user
  server.state.user = { ...plain, email: 'a<b>&c@example.com' }
  const visit = async (page) => {
    await page.goto(`${server.origin}/dashboard`, { waitUntil: server.state.client?.redirect ? 'load' : 'networkidle' })
    await page.locator('.fg-guide').waitFor()
  }
  const titles = (page) => page.locator('.fg-guide h3').allInnerTexts()
  const next = (page) => page.locator('.fg-guide li[aria-current="step"] h3').innerText()
  const inGuide = (page) => page.locator('.fg-guide a').evaluateAll((all) => all.map((link) => link.getAttribute('href')))
  const menu = (page) => page.locator('.fg-site a').evaluateAll((all) => all.map((link) => link.getAttribute('href')))
  const LINKS = ['/', '/models.html', '/docs.html']
  for (const size of Object.keys(SIZES)) {
    const page = await open(size, true)
    const save = (name) => page.screenshot({ path: path.join(out, `console-${name}-${size}.png`), fullPage: true })
    server.state.client = null
    server.state.console = { balance: 0, keys: 0 }
    await visit(page)
    assert.deepEqual(await titles(page), ['充值余额', '创建 API 密钥', '接入 Claude Code'])
    assert.deepEqual(await menu(page), LINKS)
    assert.equal(await page.locator('.fg-other').count(), 0)
    assert.equal(await page.locator('.fg-cache').count(), 0, 'the cache card is empty without a request')
    await save('no-client')

    server.state.client = { body: JSON.stringify(CLIENT) }
    await visit(page)
    assert.deepEqual(await titles(page), ['充值余额', '下载 Windows 客户端', '登录并开始对话'])
    assert.equal(await next(page), '充值余额')
    assert.deepEqual(await menu(page), [...LINKS, '/#client'])
    const phone = size === 'mobile'
    const step = page.locator('.fg-guide li').nth(1)
    assert.deepEqual(await inGuide(page), [...(phone ? [] : [CLIENT_HREF]), '/keys', '/docs.html#claude'])
    for (const text of ['加开发者微信，把准备好的话发过去。', '等充值的时候就可以先下载。', '点「登录 / 注册」，在网页上点「允许」']) await page.locator('.fg-guide').getByText(text).waitFor()
    await fits(page, `console ${size}`)
    await save('client')
    if (phone) {
      await step.getByRole('button', { name: '复制网址，到电脑上打开' }).click()
      await step.getByRole('button', { name: '已复制' }).waitFor()
      assert.equal(await clipboard(page), 'https://fluxgate.tech')
      // A browser without a clipboard shows the address instead.
      await page.evaluate(() => Object.defineProperty(navigator, 'clipboard', { value: undefined, configurable: true }))
      await step.getByRole('button').click()
      await step.getByRole('button', { name: '在电脑上打开 fluxgate.tech' }).waitFor()
      await fits(page, 'console without a clipboard')
      await save('no-clipboard')
      await page.evaluate(() => { delete navigator.clipboard })
    } else {
      const file = page.waitForEvent('download')
      await step.getByRole('link', { name: '下载' }).click()
      assert.equal(new URL((await file).url()).pathname, CLIENT_HREF)
      await step.getByText('已开始下载。Windows 拦住时，点「更多信息」→「仍要运行」。').waitFor()
      assert.equal(await step.getByRole('link', { name: '看图' }).getAttribute('href'), '/#client')
      await save('downloading')
    }
    await page.locator('.fg-guide button').first().click()
    await checkTopUp(page, server.state.user.email)
    await fits(page, `console top-up ${size}`)
    await save('topup')
    await page.keyboard.press('Escape')
    assert.equal(await page.getByRole('dialog').count(), 0)
    // Signing out without a new page: the next account must not get this address.
    // The guide goes away after signing out, so the button is pressed in the same moment.
    await page.evaluate(() => { new XMLHttpRequest().open('POST', '/api/v1/auth/logout'); document.querySelector('.fg-topup, .fg-guide button').click() })
    await page.getByRole('dialog').waitFor()
    assert.ok((await page.getByRole('dialog').innerText()).includes(message()), 'the address of the last account stayed')
    await page.keyboard.press('Escape')

    server.state.console = { balance: 5, keys: 1, requests: 3 }
    await page.goto(`${server.origin}/dashboard`, { waitUntil: 'networkidle' })
    assert.match(await page.locator('.fg-cache').innerText(), /90\.0%/)
    assert.equal(await page.locator('.fg-guide').count(), 0)

    server.state.console = { balance: 5, keys: 0 }
    await visit(page)
    assert.equal(await next(page), '下载 Windows 客户端')
    server.state.console = { balance: 5, keys: 1 }
    await visit(page)
    // A key does not show that the client is there: it may have been made for the terminal.
    assert.equal(await next(page), '下载 Windows 客户端')
    assert.equal(await page.locator('.fg-guide li.done').count(), 1)
    await save('client-key')
    await page.evaluate(() => (document.documentElement.lang = 'en'))
    await page.getByRole('heading', { name: 'Get the Windows client' }).waitFor()
    assert.deepEqual([await menu(page), await inGuide(page)], [[...LINKS, '/docs.html#en-client'], [...(phone ? [] : [CLIENT_HREF]), '/docs.html#en-claude']])
    await page.locator('.fg-guide').getByText('click “Log in or sign up”, click “Allow” on the web page').waitFor()
    await step.locator('a, button').getByText(phone ? 'Copy the address for your computer' : 'Download', { exact: true }).waitFor()
    const picture = await page.locator('.fg-site a').last().evaluate((link) => getComputedStyle(link, '::before').backgroundPositionX)
    assert.equal(picture, '-216px', 'the picture of the client link')
    await save('client-en')
    await page.context().close()
  }
  server.state.console = { balance: 0, keys: 0 }
  const page = await open('desktop', true)
  const before = problems.length
  for (const [why, answer] of Object.entries(BAD_CLIENTS)) {
    server.state.client = answer
    await visit(page)
    assert.deepEqual([(await titles(page))[1], await menu(page)], ['创建 API 密钥', LINKS], why)
  }
  // Chrome logs the server error and the blocked redirect.
  problems.splice(before, problems.length, ...problems.slice(before).filter((problem) => !/Failed to load resource|\/client\/latest\.json|localhost:/.test(problem)))
  assert.deepEqual(server.redirected, [], 'the console followed the redirect to another origin')
  await page.context().close()
  server.state.client = null
  server.state.user = plain
}

/** The line that console.js adds below the sign-in forms. */
async function signHints() {
  const LINES = {
    '/register': [['下一步会往邮箱发一个 6 位验证码。', 'Google 登录要能访问 Google。'], ['Next, a 6-digit code is sent to your email.', ' Google sign-in needs access to Google.']],
    '/email-verify': [[`没收到？先看看垃圾邮件，还没有就加微信 ${WECHAT}。`], [`No mail? Look in the spam folder first, or write to WeChat ${WECHAT}.`]],
    '/login': [[`忘记密码？加微信 ${WECHAT}。`], [`Forgot your password? Write to WeChat ${WECHAT}.`]],
  }
  for (const size of Object.keys(SIZES)) {
    const page = await open(size, false)
    const hints = () => page.locator('.fg-hint').allInnerTexts()
    for (const [url, [zh, en]] of Object.entries(LINES)) {
      server.state.sign = { google: true }
      await page.goto(server.origin + url, { waitUntil: 'networkidle' })
      assert.deepEqual(await hints(), [zh.join('')], url)
      await fits(page, `${url} ${size}`)
      await page.screenshot({ path: path.join(out, `console-sign${url.replace('/', '-')}-${size}.png`) })
      await page.evaluate(() => (document.documentElement.lang = 'en'))
      await page.getByText(en[0]).waitFor()
      assert.deepEqual(await hints(), [en.join('')], url)
    }
    server.state.sign = { forgot: true }
    await page.goto(`${server.origin}/login`, { waitUntil: 'networkidle' })
    assert.deepEqual(await hints(), [])
    await page.goto(`${server.origin}/register`, { waitUntil: 'networkidle' })
    assert.deepEqual(await hints(), [LINES['/register'][0][0]])
    await page.context().close()
  }
  server.state.sign = {}
}

/** The order of the home page, and what it keeps folded. */
async function home() {
  server.state.client = { body: JSON.stringify(CLIENT) }
  server.state.plaza = launchPlaza(0.3)
  for (const size of Object.keys(SIZES)) {
    const page = await open(size, false)
    await page.goto(server.origin, { waitUntil: 'networkidle' })
    assert.deepEqual(await page.locator('main > section[id]').evaluateAll((all) => all.map(({ id }) => id)), ['steps', 'client', 'claude', 'models', 'features', 'bench', 'faq', 'dev'])
    assert.equal(await page.locator('.fold[open]').count(), 0)
    console.log(`home ${size}: ${await page.evaluate(() => document.documentElement.scrollHeight)}px high`)
    await page.screenshot({ path: path.join(out, `home-order-${size}.png`), fullPage: true })
    // A guest's message has a blank for the address.
    await page.getByRole('button', { name: '查看微信号' }).click()
    await checkTopUp(page)
    await fits(page, `top-up ${size}`)
    await page.screenshot({ path: path.join(out, `topup-guest-${size}.png`) })
    await page.keyboard.press('Escape')
    // Its address opens a folded part, on arrival and later.
    for (const [id, inside] of [['dev', '.codePanel'], ['bench', '.benchTasks']]) {
      for (const load of [true, false]) {
        await page.goto(fresh('/', load ? `#${id}` : ''), { waitUntil: 'networkidle' })
        if (!load) await page.evaluate((hash) => (location.hash = hash), id)
        await page.locator(`#${id} .fold[open]`).waitFor()
        await page.locator(`#${id} ${inside}`).waitFor()
        await page.waitForFunction((name) => Math.abs(document.getElementById(name).getBoundingClientRect().top - 84) < 60, id)
      }
      await fits(page, `#${id} ${size}`)
      await page.screenshot({ path: path.join(out, `home-${id}-open-${size}.png`) })
    }
    await page.context().close()
  }
  // With normal motion too, nothing in an opened part stays invisible.
  const moving = await browser.newContext({ viewport: SIZES.desktop, reducedMotion: 'no-preference' })
  const page = await moving.newPage()
  await page.goto(`${server.origin}/#dev`, { waitUntil: 'networkidle' })
  await page.waitForFunction(() => document.getElementById('dev').getBoundingClientRect().top < 200)
  await page.waitForFunction(() => [...document.querySelectorAll('#dev, #dev *')].every((element) => getComputedStyle(element).opacity !== '0'))
  await moving.close()
  server.state.client = null
}

/** The page that signs in the desktop client, up to the click on 允许, which only the user makes. */
async function connect() {
  const plain = server.state.user
  const hash = (language, expires = Date.now() / 1000 + 300) => `#p=54321&k=${'A'.repeat(87)}&s=${'B'.repeat(22)}&x=${Math.floor(expires)}${language === 'en' ? '&l=en' : ''}`
  const TEXTS = {
    zh: { ask: '允许客户端使用这个账号？', signIn: '登录 Fluxgate 客户端', allow: '允许', empty: '余额是 0，充值到账后就能对话。', topUp: '去充值', done: '请回到 Fluxgate 客户端。这个网页可以关掉。', again: '回到 Fluxgate 客户端，重新点一次登录。', window: undefined },
    en: { ask: 'Let the app use this account?', signIn: 'Sign in to the Fluxgate app', allow: 'Allow', empty: 'Your balance is 0. You can chat once your top-up has arrived.', topUp: 'Top up', done: 'Go back to the Fluxgate app. You can close this page.', again: 'Go back to the Fluxgate app and sign in again.', window: ['Copy the WeChat ID', 'Copy the message', `${10 * CNY_PER_USD} yuan = 10 US dollars of balance.`] },
  }
  const before = server.requests.length
  const errors = problems.length
  for (const size of Object.keys(SIZES)) {
    for (const language of ['zh', 'en']) {
      const text = TEXTS[language]
      const visit = async (page, name, address) => {
        // #done and #failed carry no language: it is kept from the request in this tab.
        await page.goto(fresh('/connect.html', hash(language)), { waitUntil: 'networkidle' })
        await page.goto(fresh('/connect.html', address), { waitUntil: 'networkidle' })
        await page.locator('h1').waitFor()
        await fits(page, `connect ${name} ${size}`)
        await page.screenshot({ path: path.join(out, `connect-${name}-${language}-${size}.png`) })
      }
      const empty = (page) => page.getByText(text.empty).count()
      const guest = await open(size, false)
      await visit(guest, 'guest', hash(language))
      await guest.getByRole('heading', { name: text.signIn }).waitFor()
      await visit(guest, 'done-guest', '#done')
      await guest.getByText(text.done).waitFor()
      assert.equal(await empty(guest), 0)
      for (const [name, address] of [['failed', '#failed'], ['expired', hash(language, Date.now() / 1000 - 5)]]) {
        await visit(guest, name, address)
        await guest.getByText(text.again).waitFor()
      }
      await guest.context().close()

      const page = await open(size, true)
      for (const balance of [5, 0]) {
        server.state.user = { ...plain, balance }
        await visit(page, `ask-${balance}`, hash(language))
        await page.getByRole('heading', { name: text.ask }).waitFor()
        await page.getByRole('button', { name: text.allow, exact: true }).waitFor()
        assert.equal(await empty(page), balance ? 0 : 1)
        await visit(page, `done-${balance}`, '#done')
        await page.getByText(text.done).waitFor()
        assert.equal(await empty(page), balance ? 0 : 1)
      }
      await page.locator('.connect').getByRole('button', { name: text.topUp }).click()
      await checkTopUp(page, plain.email, text.window)
      await page.screenshot({ path: path.join(out, `connect-topup-${language}-${size}.png`) })
      await page.context().close()
    }
  }
  server.state.user = plain
  assert.ok(!server.requests.slice(before).some((url) => /keys|groups/.test(url)), 'a key was read without a click on 允许')
  assert.deepEqual(problems.slice(errors), [])
}

/** The parts of the docs for the client, and every address that leads into them. */
async function docs() {
  for (const published of [true, false]) {
    server.state.client = published ? { body: JSON.stringify(CLIENT) } : null
    const page = await open('desktop', false)
    for (const prefix of ['', 'en-']) {
      await page.goto(fresh('/docs.html', `#${prefix}start`), { waitUntil: 'networkidle' })
      const ids = await page.locator('.docsBody [id]').evaluateAll((all) => all.map(({ id }) => id))
      for (const id of ['claude', 'claude-mac', 'why', 'keys', ...(published ? ['client', 'client-login', 'client-use', 'client-help'] : [])]) assert.ok(ids.includes(prefix + id), `#${prefix}${id}`)
      assert.equal(ids.includes(`${prefix}client`), published)
      assert.equal(ids[ids.indexOf(`${prefix}keys`) + 1], `${prefix}claude`)
      const text = await page.locator('.docsBody').innerText()
      assert.ok(!text.includes('{{'), 'a placeholder is left in the docs')
      const start = await page.locator('.docsBody section').first().innerText()
      assert.doesNotMatch(start, /sk-|https:|ANTHROPIC/)
      assert.equal(/客户端|the client/.test(start), published)
      if (published) assert.doesNotMatch(await page.locator('.docsBody > .lede').innerText(), /只支持|Only/)
      await page.screenshot({ path: path.join(out, `docs-${prefix}${published ? 'client' : 'none'}.png`), fullPage: true })
      await page.getByRole('searchbox').fill(prefix ? 'keep it safe' : '保管密钥')
      assert.deepEqual(await page.locator('.docsBody h2').allInnerTexts(), [prefix ? 'Create a key and keep it safe' : '创建和保管密钥'])
    }
    await page.context().close()
  }
  server.state.client = null
}

/** States that need a different server answer, so they run after everything else. */
async function states() {
  const page = await open('mobile', true)
  server.state.keys = []
  await page.goto(`${server.origin}/playground.html`)
  if (!playgroundClosed) {
    await page.getByRole('link', { name: '去创建密钥' }).waitFor()
    await page.screenshot({ path: path.join(out, 'playground-no-key-mobile.png') })
  }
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
  await crawl()
  await client()
  await home()
  await consoleGuide()
  await signHints()
  await connect()
  await docs()
  await prices()
  await states()
  assert.deepEqual(problems, [])
  console.log(`ok, screenshots in ${out}`)
} finally {
  await browser.close()
  server.close()
}
