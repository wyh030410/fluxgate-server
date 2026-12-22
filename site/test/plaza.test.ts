import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import {
  compareRows, formatUsd, officialSaving, officialTiers, offersOf, paidTiers, rateOf, sampleModels, savingLabel, tierLabel, unitPrices,
  type Offer, type Plaza,
} from '../src/lib/plaza.ts'

const fixture = new URL('../../tools/site-check/fixtures/model-plaza.json', import.meta.url)
const plaza = () => JSON.parse(readFileSync(fixture, 'utf8')).data as Plaza
const offer = (name: string, change?: (offer: Offer) => void): Offer => {
  const found = offersOf(plaza()).find((entry) => entry.model.name === name)!
  change?.(found)
  return found
}

test('prices are per million tokens after the group multiplier', () => {
  const [base, long] = paidTiers(offer('claude-opus-5-5'))
  assert.equal(base!.prices.input_price, 2.5)
  assert.equal(base!.prices.cache_write_price, 3.125)
  assert.equal(base!.prices.cache_write_1h_price, 5)
  assert.equal(long!.min, 200_000)
  assert.equal(long!.prices.output_price, 18.75)
  assert.equal(officialTiers(offer('claude-opus-5-5').model)[1]!.prices.input_price, 10)
})

test("the user's own multiplier replaces the group's, including zero", () => {
  assert.equal(rateOf(offer('claude-sonnet-5-5', (o) => (o.group.user_rate_multiplier = 0.3))), 0.3)
  const free = offer('claude-sonnet-5-5', (o) => (o.group.user_rate_multiplier = 0))
  assert.equal(paidTiers(free)[0]!.prices.input_price, 0)
  assert.equal(formatUsd(0), '$0.00')
})

test('image models use the independent image multiplier and size tiers', () => {
  const image = offer('fixture-image-model')
  assert.equal(rateOf(image), 1)
  assert.deepEqual(unitPrices(image), [{ label: '1K', price: 0.04 }, { label: '4K', price: 0.12 }])
  assert.deepEqual(paidTiers(image), [])
  image.group.image_rate_independent = false
  assert.equal(rateOf(image), 0.8)
})

test('relative intervals are resolved against the base price', () => {
  const relative = offer('claude-sonnet-5-5', (o) => {
    o.model.pricing!.intervals = [
      { min_tokens: 0, max_tokens: 200_000 },
      { min_tokens: 200_000, max_tokens: null, input_multiplier: 2, output_multiplier: 1.5, cache_write_multiplier: 2 },
    ]
  })
  const [base, long] = paidTiers(relative)
  assert.equal(base!.prices.input_price, 1.5)
  assert.equal(long!.prices.input_price, 3)
  assert.equal(long!.prices.output_price, 11.25)
  assert.equal(long!.prices.cache_write_1h_price, 6)
  assert.equal(long!.prices.cache_read_price, 0.15)
})

test('an unknown price stays unknown instead of becoming zero', () => {
  assert.equal(paidTiers(offer('fixture-text-model'))[0]!.prices.cache_write_price, null)
  assert.equal(formatUsd(null), '—')
  assert.deepEqual(paidTiers(offer('fixture-text-model', (o) => (o.model.pricing = null))), [])
})

test('labels', () => {
  assert.equal(tierLabel({ min_tokens: 0, max_tokens: 200_000 }), '≤200K')
  assert.equal(tierLabel({ min_tokens: 1_000_000, max_tokens: null }), '>1M')
  assert.equal(formatUsd(2.5), '$2.50')
  assert.equal(formatUsd(0.125), '$0.125')
  assert.equal(savingLabel(officialSaving(offer('claude-opus-5-5'))), '比官方低 50%')
  assert.equal(savingLabel(-0.1), '比官方高 10%')
  assert.equal(savingLabel(0), '与官方同价')
  assert.equal(savingLabel(null), null)
})

test('comparison marks the lowest price and matches long-context tiers by start', () => {
  const rows = compareRows([offer('claude-opus-5-5'), offer('claude-sonnet-5-5')])
  const input = rows.find((row) => row.label === '输入 / 1M')!
  assert.deepEqual(input.cells, ['$2.50', '$1.50'])
  assert.deepEqual(input.best, [1])
  const long = rows.find((row) => row.label === '输入 / 1M（>200K）')!
  assert.deepEqual(long.cells, ['$5.00', null])
  assert.deepEqual(long.best, [])
})

test('the sample command only gets model names that are safe in a shell', () => {
  const named = (...names: string[]) => {
    const data = plaza()
    const model = data.groups![0]!.models![0]!
    data.groups = [{ ...data.groups![0]!, models: names.map((name) => ({ ...model, name })) }]
    return sampleModels(data)
  }
  assert.deepEqual(named('claude-opus-5-5', 'org/model_1.0:free', 'claude-opus-5-5'), ['claude-opus-5-5', 'org/model_1.0:free'])
  assert.deepEqual(named("a'; rm -rf ~; '", 'a b', 'a"b', '$(id)', 'a\n', '模型', ''), [])
})
