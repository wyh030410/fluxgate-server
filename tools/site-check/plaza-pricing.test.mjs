import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import vm from 'node:vm'

const window = {}
let widget
vm.runInNewContext(readFileSync(new URL('../../web/plaza/plaza.js', import.meta.url), 'utf8'), {
  window, document: {}, HTMLElement: class {},
  customElements: { get() {}, define(name, constructor) { widget = constructor } },
})
const { basePrice } = window.ModelPlaza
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
