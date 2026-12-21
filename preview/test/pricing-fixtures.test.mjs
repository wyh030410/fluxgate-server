import assert from 'node:assert/strict'
import { test } from 'node:test'
import { sitePriceStatus } from '../src/pricing.js'

test('explicit unpriced models are never replaced by directory prices', () => {
  for (const id of ['claude-opus-5','claude-sonnet-5','claude-sonnet-5-5','claude-mythos-5-2','claude-sonnet-4-6']) {
    assert.deepEqual(sitePriceStatus({ id, pricing_config_status: 'explicit', site_price: null, directory_usd: 75 }), { label: '未定价', source: 'explicit' })
  }
})
test('only a trusted fallback may retain its provenance, and missing or invalid fields stay unknown', () => {
  assert.deepEqual(sitePriceStatus({ pricing_config_status: 'fallback', fallback_source: 'approved-route', site_price: 75 }), { label: '未定价', source: 'fallback', detail: 'approved-route' })
  assert.deepEqual(sitePriceStatus({ pricing_config_status: 'fallback', site_price: 75 }), { label: '未知', source: 'unknown' })
  assert.deepEqual(sitePriceStatus({ pricing_config_status: 'invalid', site_price: 75 }), { label: '未知', source: 'unknown' })
})
