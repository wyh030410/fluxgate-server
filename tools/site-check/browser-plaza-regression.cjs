// From the repository root: node tools/site-check/browser-plaza-regression.cjs [git revision]
// Requires playwright-core and a Chrome executable (set CHROME_PATH if needed).
const { chromium } = require('playwright-core')
const assert = require('node:assert/strict')
const { execFileSync } = require('node:child_process')
const { mkdirSync } = require('node:fs')
const path = require('node:path')
const { test } = require('node:test')

const revision = process.argv[2] || 'HEAD'
const origin = 'http://127.0.0.1'

async function serve(page, pricingResponse) {
  await page.route('**/*', async route => {
    const url = new URL(route.request().url())
    if (url.origin !== origin) return route.abort()
    if (url.pathname === '/api/pricing') return route.fulfill(pricingResponse)
    if (url.pathname === '/plaza/official.json') {
      return route.fulfill({ json: { models: { 'deepseek-v4-flash': [0.15, 0.6, 0.003, 'deepseek'] } } })
    }
    if (url.pathname.startsWith('/api/')) return route.fulfill({ json: {} })
    const types = { '.html': 'text/html', '.css': 'text/css', '.js': 'application/javascript', '.svg': 'image/svg+xml' }
    const contentType = types[path.extname(url.pathname)]
    if (!contentType) return route.fulfill({ status: 404, body: '' })
    const body = execFileSync('git', ['show', revision + ':web' + url.pathname])
    return route.fulfill({ body, contentType: contentType + '; charset=utf-8' })
  })
  await page.goto(origin + '/models.html')
}

async function run(page, width, phase) {
  await serve(page, { json: require('./fixtures/pricing-phase' + phase + '.json') })
  assert.equal(await page.evaluate(() => innerWidth), width)
  const plaza = page.locator('model-plaza')
  const vendor = phase === 1 ? '其他' : 'DeepSeek'
  await plaza.locator('[data-go][aria-label="' + vendor + '"]').click()
  if (phase === 1) {
    await plaza.locator('[data-view=model]').click()
    const lowest = plaza.locator('[data-open="qa-fallback-37.5"] .r .x')
    assert.equal(await lowest.innerText(), '未定价')
    return
  }
  await plaza.locator('[data-go][aria-label="其他"]').click()
  const cases = [
    ['qa-fallback-37.5', '未定价：本站未设常规售价，特定账户设置下仍可能收费。'],
    ['qa-expr-invalid', '未知：暂无法确认本站售价。']
  ]
  for (const [name, description] of cases) {
    const entry = plaza.locator('.mc').filter({ hasText: name }).first()
    if (!await entry.isVisible()) await plaza.locator('button.ch').first().click()
    assert.ok((await entry.innerText()).includes(description))
    await entry.locator('[data-pick]').click()
  }
  await plaza.locator('[data-cmp-open]').click()
  const dialog = plaza.locator('[role=dialog]')
  const cells = dialog.locator('tr').filter({ hasText: '站内价格状态' }).locator('td')
  assert.deepEqual(await cells.allInnerTexts(), cases.map(([, description]) => description))
  await dialog.locator('[data-cmp-close]').click()
  await plaza.locator('[data-view=model]').click()
  for (const [name, description] of cases) {
    const row = plaza.locator('[data-open="' + name + '"]').locator('..')
    assert.ok((await row.innerText()).includes(description))
  }
  await plaza.locator('[data-view=channel]').click()
  await plaza.locator('[data-go][aria-label="DeepSeek"]').click()
  const card = plaza.locator('.mc').filter({ hasText: 'deepseek-v4-flash' }).first()
  if (!await card.isVisible()) await plaza.locator('button.ch').first().click()
  const price = card.locator('.pg dd').filter({ hasText: '1M 输入' })
  await price.waitFor()
  const metrics = await price.evaluate(dd => {
    const box = dd.closest('.mc').getBoundingClientRect()
    const range = document.createRange()
    range.selectNodeContents(dd)
    return Array.from(range.getClientRects(), r => ({
      left: r.left, right: r.right, cardLeft: box.left, cardRight: box.right
    }))
  })
  assert.ok(metrics.length)
  assert.ok(metrics.every(r => r.left >= r.cardLeft - 1 && r.right <= r.cardRight + 1), JSON.stringify(metrics))
}

test('pricing DOM ' + revision, async t => {
  const browser = await chromium.launch({ channel: 'chrome', executablePath: process.env.CHROME_PATH })
  try {
    for (const status of [404, 500]) {
      await t.test('legacy pricing HTTP ' + status, async () => {
        const page = await browser.newPage()
        try {
          await serve(page, { status, body: 'Unavailable' })
          await page.locator('model-plaza [data-contract-copy]').waitFor()
          assert.equal(await page.locator('model-plaza .state').innerText(), '模型价格读取失败（HTTP ' + status + '）')
        } finally { await page.close() }
      })
    }
    for (const width of [390, 1280]) {
      for (const phase of [1, 2]) {
        await t.test(width + 'px ' + (phase === 1 ? 'fallback label' : 'official price bounds'), async () => {
          const page = await browser.newPage({ viewport: { width, height: 900 } })
          try {
            await run(page, width, phase)
          } finally {
            const output = process.env.PLAZA_EVIDENCE_DIR
            if (output) {
              mkdirSync(output, { recursive: true })
              await page.screenshot({ path: path.join(output, width + '-phase' + phase + '.png'), fullPage: true })
            }
            await page.close()
          }
        })
      }
    }
  } finally { await browser.close() }
})
