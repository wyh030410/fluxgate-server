import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import vm from 'node:vm'

const window = {}; let Widget
vm.runInNewContext(readFileSync(new URL('../../web/plaza/plaza.js', import.meta.url), 'utf8'), { window, document: {}, HTMLElement: class {}, localStorage: { getItem: () => null }, customElements: { get() {}, define(_, c) { Widget = c } } })
const { normalize } = window.ModelPlaza
const raw = (states) => ({ vendors: [{ id: 1, name: 'Fixture' }], group_ratio: { default: 1 }, data: states.map(([name, status, ratio]) => ({ model_name: name, vendor_id: 1, model_ratio: ratio, completion_ratio: 1, pricing_config_status: status, enable_groups: ['default'] })) })
const view = (models) => Object.assign(Object.create(Widget.prototype), { vendors: normalize(raw(models)), perf: new Map(), official: { models: {} }, site: {}, getAttribute: () => null, hasAttribute: () => false, cfg: { channels: {}, cards: {}, custom: [], order: {} }, filters: new Set(), q: '', all: false, sort: 'default', filterOpen: false, _pairs: new Map(), _reg: new Map(), picks: new Map(), editing: false, chOverride: () => ({}) })

test('model view never renders fallback or unknown rates as a lowest price', () => {
  for (const states of [ [['unknown', 'unknown', 37.5]], [['fallback', 'fallback', 37.5]], [['unknown', undefined, 37.5]], [['fallback', 'fallback', 37.5], ['explicit', 'explicit', 0]], [['fallback', 'fallback', 37.5], ['same-value-explicit', 'explicit', 37.5]] ]) {
    const v = view(states); const html = v.modelTree(v.vendors[0])
    if (states.some((x) => x[1] === 'explicit')) assert.match(html, /\$0|\$75/)
    else assert.doesNotMatch(html, /最低\$75|最低.*\$75/)
    if (states.length === 1 && states[0][1] === 'fallback') assert.match(html, /未定价/)
    if (states.length === 1 && states[0][1] !== 'fallback') assert.match(html, /未知/)
    assert.doesNotMatch(html, /fallback.*\$75/)
  }
})

test('price grid remains two readable columns at desktop and phone breakpoints', () => {
  const source = readFileSync(new URL('../../web/plaza/plaza.js', import.meta.url), 'utf8')
  assert.match(source, /\.pg\{display:grid;grid-template-columns:repeat\(2,minmax\(0,1fr\)\)/)
  assert.match(source, /@media\(max-width:560px\)\{\.pg\{grid-template-columns:repeat\(2,minmax\(0,1fr\)\)/)
})
