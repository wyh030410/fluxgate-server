// From repository root: node tools/site-check/plaza-status-focus-regression.cjs [revision]
// A real headless browser checks that a status countdown updates only its notice.
const { chromium } = require('playwright-core')
const assert = require('node:assert/strict')
const { execFileSync } = require('node:child_process')
const { mkdirSync } = require('node:fs')
const path = require('node:path')
const { test } = require('node:test')

const revision = process.argv[2] || 'HEAD'
const origin = 'http://127.0.0.1'
const pricing = require('./fixtures/pricing-phase2.json')

async function exercise(page, width) {
  let pricingCalls = 0, statusCalls = 0
  await page.route('**/*', async route => {
    const url = new URL(route.request().url())
    if (url.origin !== origin) return route.abort()
    if (url.pathname === '/api/pricing') { pricingCalls++; return route.fulfill({ json: pricing }) }
    if (url.pathname === '/api/status') {
      statusCalls++
      if (statusCalls < 3) return route.fulfill({ status: 503, headers: { 'content-type': 'application/json', 'retry-after': '1' }, json: { error: 'pending_contract', retry: true } })
      return route.fulfill({ json: { data: {} } })
    }
    if (url.pathname === '/plaza/official.json') return route.fulfill({ json: { models: {} } })
    if (url.pathname === '/plaza/plaza.config.json') return route.fulfill({ json: {} })
    if (url.pathname.startsWith('/api/')) return route.fulfill({ json: {} })
    const types = { '.html': 'text/html', '.css': 'text/css', '.js': 'application/javascript', '.svg': 'image/svg+xml', '.json': 'application/json' }
    const contentType = types[path.extname(url.pathname)]
    if (!contentType) return route.fulfill({ status: 404, body: '' })
    return route.fulfill({ body: execFileSync('git', ['show', revision + ':web' + url.pathname]), contentType: contentType + '; charset=utf-8' })
  })
  await page.goto(origin + '/models.html')
  const plaza = page.locator('model-plaza')
  await plaza.locator('.contract-notice').waitFor()
  for (let i = 0; i < 24; i++) {
    await page.keyboard.press('Tab')
    if (await plaza.evaluate(node => !!node.shadowRoot.activeElement && node.shadowRoot.activeElement.classList.contains('vc'))) break
  }
  const before = await plaza.evaluate(node => ({ active: node.shadowRoot.activeElement, marker: node.shadowRoot.activeElement && node.shadowRoot.activeElement.outerHTML }))
  assert.ok(before.marker, 'Tab must reach a real vendor control')
  await page.waitForTimeout(2200)
  const after = await plaza.evaluate((node, marker) => ({
    notice: !!node.shadowRoot.querySelector('.contract-notice'),
    same: node.shadowRoot.activeElement && node.shadowRoot.activeElement.outerHTML === marker,
    connected: !!node.shadowRoot.activeElement && node.shadowRoot.activeElement.isConnected
  }), before.marker)
  assert.equal(pricingCalls, 1, 'status retries must not duplicate pricing')
  assert.equal(statusCalls, 3, 'status must retry through two 503s then 200')
  assert.equal(after.notice, false, '200 removes the status notice')
  assert.equal(after.same, true, 'focus remains on the same vendor control')
  assert.equal(after.connected, true)
}

test('status countdown preserves DOM focus ' + revision, async t => {
  const browser = await chromium.launch({ channel: 'chrome', executablePath: process.env.CHROME_PATH })
  try {
    for (const width of [390, 1280]) await t.test(width + 'px', async () => {
      const page = await browser.newPage({ viewport: { width, height: 900 } })
      try { await exercise(page, width) }
      finally {
        if (process.env.PLAZA_EVIDENCE_DIR) {
          mkdirSync(process.env.PLAZA_EVIDENCE_DIR, { recursive: true })
          await page.screenshot({ path: path.join(process.env.PLAZA_EVIDENCE_DIR, width + '-status-recovered.png'), fullPage: true })
        }
        await page.close()
      }
    })
  } finally { await browser.close() }
})
