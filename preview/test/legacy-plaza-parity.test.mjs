import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import vm from 'node:vm'
import { test } from 'node:test'

const window = {}
let Widget
vm.runInNewContext(readFileSync(new URL('../../web/plaza/plaza.js', import.meta.url), 'utf8'), {
  window, document: {}, HTMLElement: class {}, localStorage: { getItem() { return null } },
  customElements: { get() {}, define(_, value) { Widget = value } },
})
const { basePrice, normalize } = window.ModelPlaza

test('legacy plaza actual parser retains zero, missing and cache-write distinctions', () => {
  const normal = basePrice({ model_ratio: 1, completion_ratio: 2, cache_ratio: 0, create_cache_ratio: 1.25 })
  assert.deepEqual(JSON.parse(JSON.stringify(normal)), { input: 2, output: 4, cache: 0, cacheWrite: 2.5 })
  const missing = basePrice({ model_ratio: 1, completion_ratio: 2, cache_ratio: null })
  assert.equal(missing.cache, null)
  assert.equal(missing.cacheWrite, null)
  const tiered = basePrice({ billing_mode: 'tiered_expr', billing_expr: 'tier("base", p + c * 2 + cr * 0.1 + cc * 1.25 + cc1h * 2.5)' })
  assert.equal(tiered.cacheWrite, 1.25)
  assert.equal(tiered.cacheWrite1h, 2.5)
})

test('legacy plaza actual normalize preserves model id and group ratio', () => {
  const vendors = normalize({ vendors: [{ id: 9, name: 'Anthropic' }], group_ratio: { default: 1, team: 2 }, usable_group: {}, data: [{ model_name: 'claude-opus-5', vendor_id: 9, enable_groups: ['default', 'team'], model_ratio: 1, completion_ratio: 2, cache_ratio: 0.1, create_cache_ratio: 1.25 }] })
  const model = vendors[0].models[0]
  assert.equal(model.name, 'claude-opus-5')
  assert.equal(model.channels.length, 2)
  assert.deepEqual(JSON.parse(JSON.stringify(model.channels.map(c => [c.id, c.ratio]))), [['default', 1], ['team', 2]])
  assert.ok(Widget.prototype.modelCard.call({ perf: new Map(), compare: () => null, cardCfg: () => ({}), editing: false, picks: new Map(), pickKey: () => '', keyButton: () => '', pickButton: () => '', usdMoney: n => n == null ? '?' : `$${n}`, saveBadge: () => '' }, model, model.channels[0], { noPerf: true }).includes('claude-opus-5'))
})
