import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import vm from 'node:vm'

const window = {}
let storedUser = null
let widget
vm.runInNewContext(readFileSync(new URL('../../web/plaza/plaza.js', import.meta.url), 'utf8'), {
  window, document: {}, HTMLElement: class {},
  localStorage: { getItem: (key) => key === 'user' ? storedUser : null },
  customElements: { get() {}, define(name, constructor) { widget = constructor } },
})
const { basePrice, normalize, pricingConfigStatus } = window.ModelPlaza
const dynamic = (billing_expr) => basePrice({ billing_mode: 'tiered_expr', billing_expr, model_ratio: 37.5 })
const haiku = 'len <= 100000 ? tier("base", (p * 0.20 + c + cr * 0.02 + (cc + cc1h + cc12h) * 0.25) / 7.3) : tier("long", (p + c * 5 + cr * 0.10 + (cc + cc1h + cc12h) * 1.25) / 7.3)'
const opus = 'tier("base", (p * 8 + c * 40 + cr * 0.40 + (cc + cc1h + cc12h) * 10) / 7.3)'

test('published Claude prices and complete-input boundary', () => {
  const h = dynamic(haiku)
  assert.equal(h.tiers[0].maxLen, 100000)
  for (const [tier, expected] of [[h.tiers[0], [0.2, 1, 0.02, 0.25]],
    [h.tiers[1], [1, 5, 0.1, 1.25]], [dynamic(opus).tiers[0], [8, 40, 0.4, 10]]]) {
    const [input, output, read, write] = expected
    for (const [field, price] of Object.entries({p: input, c: output, cr: read, cc: write, cc1h: write, cc12h: write})) {
      assert.equal(tier[field], price / 7.3)
    }
  }
  assert.equal(h.input, 0.2 / 7.3)
  assert.equal(dynamic(opus).cacheWrite, 10 / 7.3)
})

test('incomplete or unsupported expressions have no inferred price or savings', () => {
  for (const expr of ['len <= 1 ? tier("a", p) : tier("b", f(c))', 'tier("base", p) * 2',
    'tier("base", (p + c) / 0)', 'tier("base", p +)', 'tier("base", p * c)']) {
    const base = dynamic(expr)
    assert.equal(base.input, null)
    assert.equal(base.dynamic, true)
    assert.equal(widget.prototype.compare.call({ topup: 7.3, fx: 7.3 }, { base }, 1), null)
  }
})

test('ordinary ratios, fixed requests and simple expressions', () => {
  assert.equal(basePrice({model_ratio: 2.5, completion_ratio: 3}).output, 15)
  assert.equal(dynamic('tier("base", fixed(0.04))').perCall, 0.04)
  assert.equal(dynamic('tier("base", 2e-1 * p + p + c * 20)').input, 1.2)
})

test('backend pricing status gates public premium without model-name inference', () => {
  assert.equal(pricingConfigStatus('explicit'), 'explicit')
  assert.equal(pricingConfigStatus('fallback'), 'fallback')
  for (const value of [undefined, '', 'invalid']) assert.equal(pricingConfigStatus(value), 'unknown')
  const models = normalize({ vendors: [{ id: 1, name: 'Fixture' }], group_ratio: { default: 1 }, data: [
    { model_name: 'explicit-name', vendor_id: 1, model_ratio: 1, completion_ratio: 1, pricing_config_status: 'explicit', enable_groups: ['default'] },
    { model_name: 'fallback-name', vendor_id: 1, model_ratio: 37.5, pricing_config_status: 'fallback', enable_groups: ['default'] },
    { model_name: 'unknown-name', vendor_id: 1, model_ratio: 37.5, enable_groups: ['default'] },
  ] })[0].models
  const view = { topup: 7.3, fx: 7.3, official: { models: { 'explicit-name': [1, 1], 'fallback-name': [1, 1], 'unknown-name': [1, 1] } } }
  assert.ok(widget.prototype.compare.call(view, models[0], 1))
  assert.equal(widget.prototype.compare.call(view, models[1], 1), null)
  assert.equal(widget.prototype.compare.call(view, models[2], 1), null)
})

test('public plaza hides key controls on ordinary and group cards for anonymous and signed-in visitors', () => {
  const html = readFileSync(new URL('../../web/models.html', import.meta.url), 'utf8')
  const tag = /<model-plaza\s+([^>]+)>/.exec(html)?.[1] || ''
  const attrs = new Set([...tag.matchAll(/\b([\w-]+)(?:=|\s|$)/g)].map((m) => m[1]))
  assert.ok(attrs.has('no-key'), 'the public plaza must opt out of key controls')
  assert.ok(attrs.has('no-perf'), 'the public plaza must opt out of unverified per-model performance')
  const channel = { id: 'public', title: 'Public', desc: 'public group', tags: [], ratio: 1, models: [] }
  const localFixture = { name: 'fixture', vendor: 'Fixture vendor', base: basePrice({ model_ratio: 1, completion_ratio: 1 }), minRatio: 1, channels: [channel], endpoints: [] }
  channel.models = [localFixture]
  const vendor = { name: 'Fixture vendor', models: [localFixture], channels: [channel] }
  for (const [loggedIn, expectedUserId] of [[false, ''], [true, '42']]) {
    storedUser = loggedIn ? JSON.stringify({ id: 42 }) : null
    const view = Object.create(widget.prototype)
    Object.assign(view, { hasAttribute: (name) => attrs.has(name), getAttribute: () => null, site: {}, perf: new Map(), compare: () => null, cardCfg: () => ({}), pickKey: () => 'fixture', pickButton: () => '', picks: new Map(), editing: false, chOverride: () => ({}) })
    assert.equal(view.userId, expectedUserId, `fixture must distinguish loggedIn=${loggedIn}`)
    const ordinaryCard = view.modelCard(localFixture, null)
    const groupedCard = view.modelCard(localFixture, channel)
    assert.match(ordinaryCard, /class="mc /, `ordinary card did not render for loggedIn=${loggedIn}`)
    assert.match(groupedCard, /fixture/, `grouped card did not render for loggedIn=${loggedIn}`)
    assert.doesNotMatch(ordinaryCard, /data-key-open/, `ordinary card leaked a key control for loggedIn=${loggedIn}`)
    assert.doesNotMatch(groupedCard, /data-key-open/, `grouped card leaked a key control for loggedIn=${loggedIn}`)
    Object.assign(view, { cfg: { channels: {}, cards: {}, custom: [], order: {} }, filters: new Set(), q: '', all: false, sort: 'default', filterOpen: false, openKey: channel.id, _pairs: new Map(), vendors: [vendor] })
    const channelTree = view.channelTree(vendor)
    assert.match(channelTree, /class="tree"/, `channel tree did not render for loggedIn=${loggedIn}`)
    assert.match(channelTree, /fixture/, `channel tree did not render its model for loggedIn=${loggedIn}`)
    assert.doesNotMatch(channelTree, /key-cta|data-key-open/, `channel tree big key CTA leaked for loggedIn=${loggedIn}`)
  }
})

test('model cards show group-scaled USD for every duration and both sides of the boundary', () => {
  const view = Object.create(widget.prototype)
  Object.assign(view, { perf: new Map(), compare: () => null })
  const render = (base, ratio) => view.modelCard({ name: 'fixture', base, pricingConfigStatus: 'explicit', minRatio: ratio, channels: [], endpoints: [] }, null)
  const card = render(dynamic(haiku), 2)
  assert.match(card, /输入 ≤ 100000 tokens/)
  for (const price of ['$0.055', '$0.274', '$0.0055', '$0.068']) assert.ok(card.includes(price), price)
  assert.match(card, /long：入 \$0.274 · 出 \$1.37 · 缓存读 \$0.027 · 缓存写（短时） \$0.342 · 缓存写（1 小时） \$0.342 · 缓存写（12 小时） \$0.342 \/ 1M/)
  const opusCard = render(dynamic(opus), 1)
  for (const price of ['$1.096', '$5.479', '$0.055', '$1.37']) assert.ok(opusCard.includes(price), price)
  const distinct = render(dynamic('tier("test", cc * 2 + cc1h * 3 + cc12h * 4)'), 2)
  for (const [duration, price] of [['短时', 4], ['1 小时', 6], ['12 小时', 8]]) {
    assert.ok(distinct.includes(`缓存写入（${duration}）</dt><dd>$${price}<small>/ 1M`))
  }
  assert.match(render(dynamic('tier("unknown", other())'), 2), /输入<\/dt><dd>\?/)
})

test('comparison dialog replays tiered pricing at the complete-input boundary and never exposes fallback tiers', () => {
  const explicit = { name: 'qa-haiku', vendor: 'QA', base: dynamic(haiku), pricingConfigStatus: 'explicit', endpoints: [] }
  const fallback = { name: 'qa-fallback-37.5', vendor: 'QA', base: dynamic(haiku), pricingConfigStatus: 'fallback', endpoints: [] }
  const channel = { id: 'qa', title: 'QA', ratio: 2 }
  const dialog = { innerHTML: '', classList: { add() {} } }
  const view = Object.create(widget.prototype)
  Object.assign(view, {
    root: { querySelector: () => dialog },
    picks: new Map([['explicit', { m: explicit, c: channel }], ['fallback', { m: fallback, c: channel }]]),
    perf: new Map(), site: { price: 7.3 }, official: { fx: { CNY: 7.3 }, models: {} },
    getAttribute: (name) => ({ topup: '7.3', fx: '7.3' })[name] ?? null,
  })
  view.openCompare()
  // The card's parser makes <= 100000 base and 100001 long; the long values below are hand-calculated USD/1M × QA ratio.
  for (const value of ['$0.274', '$1.37', '$0.027', '$0.342']) assert.ok(dialog.innerHTML.includes(value), value)
  for (const label of ['缓存写入（短时）', '缓存写入（1 小时）', '缓存写入（12 小时）']) assert.ok(dialog.innerHTML.includes(label), label)
  assert.match(dialog.innerHTML, /long/)
  for (const label of ['输入 / 1M', '输出 / 1M', '缓存写入（短时） / 1M', '缓存写入（1 小时） / 1M', '缓存写入（12 小时） / 1M']) {
    const row = new RegExp(`<th scope="row">${label}</th><td[^>]*>[^<]+</td><td[^>]*>—</td>`)
    assert.match(dialog.innerHTML, row, `fallback long tier must stay unavailable for ${label}`)
  }
  assert.equal(explicit.base.tiers[0].maxLen, 100000)
  assert.equal(explicit.base.tiers[1].p * channel.ratio, 2 / 7.3)
  assert.equal(explicit.base.tiers[1].cc12h * channel.ratio, 2.5 / 7.3)
})
