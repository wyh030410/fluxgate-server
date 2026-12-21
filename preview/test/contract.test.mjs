import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'

const app = readFileSync(new URL('../src/main.jsx', import.meta.url), 'utf8')
const pricingClient = readFileSync(new URL('../src/pricing-client.js', import.meta.url), 'utf8')
const css = readFileSync(new URL('../src/style.css', import.meta.url), 'utf8')
const nginx = readFileSync(new URL('../../deploy/nginx/fluxgate-public-react-preview.conf', import.meta.url), 'utf8')

test('preview retains operational and legacy routes', () => {
  for (const route of ['/login', '/sign-up', '/home.html', '/models.html', '/docs.html', '/download/Fluxgate-Setup-0.6.3-r3-x64.exe']) assert.match(app, new RegExp(route.replace(/[.?]/g, '\\$&')))
  assert.match(pricingClient, /\/api\/pricing/)
  assert.match(app, /sitePriceStatus/)
  assert.match(app, /图片\/视频创作功能已下线/)
})
test('motion and non-WebGL fallback rules are bounded', () => {
  assert.match(css, /prefers-reduced-motion:reduce/)
  assert.doesNotMatch(css, /webgl|backdrop-filter/i)
  assert.match(css, /transition:transform \.24s ease-out/)
})
test('nginx mount is isolated under preview', () => {
  assert.match(nginx, /location \^~ \/preview\//)
  assert.match(nginx, /try_files/)
})
