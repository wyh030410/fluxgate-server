import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import {
  compareRows, discountLabel, discountLabelEn, discountOf, extraOfficialTiers, formatCny, formatUsd, officialTiers, offersOf, paidTiers,
  plazaDiscount, pricedTiers, rateOf, sampleModels, tierLabel, unitPrices,
  type Offer, type Plaza,
} from '../src/lib/plaza.ts'
import { FEATURED, INTELLIGENCE, parseModel } from '../src/lib/models.ts'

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
})

const launchFile = new URL('../../tools/site-check/fixtures/model-plaza-launch.json', import.meta.url)
/** The models on sale at launch, at the given group multiplier. */
const launch = (rate: number, change?: (offers: Offer[]) => void): Plaza => {
  const data = JSON.parse(readFileSync(launchFile, 'utf8')).data as Plaza
  for (const group of data.groups!) group.rate_multiplier = rate
  change?.(offersOf(data))
  return data
}

test('the discount follows the multiplier sub2api returns', () => {
  for (const [rate, zh, en] of [
    [0.3, '官方价三折', '30% of official price'],
    [0.275, '官方价2.75 折', '27.5% of official price'],
    [0.85, '官方价8.5 折', '85% of official price'],
  ] as const) {
    const plaza = launch(rate)
    assert.equal(plazaDiscount(plaza), rate)
    for (const offer of offersOf(plaza)) assert.equal(discountOf(offer), rate, offer.model.name)
    assert.equal(discountLabel(rate), zh)
    assert.equal(discountLabelEn(rate), en)
  }
  assert.equal(plazaDiscount(launch(0.3, ([first]) => (first!.group.user_rate_multiplier = 0.2))), 0.2)
  assert.equal(discountLabel(null), null)
})

test('a price that is not below the official one is not compared with it', () => {
  for (const rate of [1, 1.2]) {
    const plaza = launch(rate)
    assert.equal(plazaDiscount(plaza), null)
    for (const offer of offersOf(plaza)) {
      assert.equal(discountOf(offer), null)
      assert.deepEqual(extraOfficialTiers(offer), [])
      for (const { official } of pricedTiers(offer)) assert.ok(Object.values(official).every((price) => price == null))
    }
    assert.deepEqual(compareRows(offersOf(plaza)).filter(({ label }) => /官方|折扣/.test(label)), [])
  }
  // Only the output price is not lower: that one is not compared, and there is no common discount to name.
  const mixed = offersOf(launch(0.3, ([first]) => (first!.model.pricing!.output_price = 1)))[0]!
  assert.equal(discountOf(mixed), null)
  assert.equal(pricedTiers(mixed)[0]!.official.input_price, 1)
  assert.equal(pricedTiers(mixed)[0]!.official.output_price, null)
})

test('without an official price there is no comparison, and no discount for all models', () => {
  const plaza = launch(0.3, ([first]) => (first!.model.official_pricing = null))
  const [first, second] = offersOf(plaza)
  assert.equal(discountOf(first!), null)
  assert.equal(paidTiers(first!)[0]!.prices.input_price, 0.3)
  assert.equal(discountOf(second!), 0.3)
  assert.equal(plazaDiscount(plaza), null)
  assert.equal(plazaDiscount(null), null)
})

test('no discount is named for all models when some hours cost more', () => {
  assert.equal(plazaDiscount(launch(0.3, ([first]) => (first!.group.peak_rate_enabled = true))), null)
})

test('yuan prices are the dollar price times the configured rate, without rounding small ones away', () => {
  assert.equal(formatCny(3, 5), '¥15.00')
  assert.equal(formatCny(0.3, 7), '¥2.10')
  assert.equal(formatCny(0.003, 5), '¥0.015')
  assert.equal(formatCny(0.034375, 7), '¥0.240625')
  assert.equal(formatCny(0.0000001, 5), '¥5e-7')
  assert.equal(formatCny(0, 5), '¥0.00')
  assert.equal(formatCny(null, 5), '—')
})

test('comparison marks the lowest price and matches long-context tiers by start', () => {
  const rows = compareRows([offer('claude-opus-5-5'), offer('claude-sonnet-5-5')])
  const input = rows.find((row) => row.label === '输入 / 1M')!
  assert.deepEqual(input.cells, [2.5, 1.5].map((price) => `${formatUsd(price)}\n${formatCny(price)}`))
  assert.deepEqual(input.best, [1])
  const long = rows.find((row) => row.label === '输入 / 1M（>200K）')!
  assert.deepEqual(long.cells, [`$5.00\n${formatCny(5)}`, null])
  assert.deepEqual(rows.find((row) => row.label === '折扣')!.cells, ['官方价五折', '官方价五折'])
  assert.deepEqual(long.best, [])
})

/** The sample models when the gateway returns these names. */
const named = (...names: string[]) => {
  const data = plaza()
  const model = data.groups![0]!.models![0]!
  data.groups = [{ ...data.groups![0]!, models: names.map((name) => ({ ...model, name })) }]
  return sampleModels(data)
}

test('the sample command only gets model names that are safe in a shell', () => {
  assert.deepEqual(named('claude-opus-5-5', 'org/model_1.0:free', 'claude-opus-5-5'), ['claude-opus-5-5', 'org/model_1.0:free'])
  assert.deepEqual(named("a'; rm -rf ~; '", 'a b', 'a"b', '$(id)', 'a\n', '模型', ''), [])
})

test('the sample command offers the newest model of each family first, then the others from new to old', () => {
  assert.deepEqual(sampleModels(launch(0.3)), [
    'claude-opus-5-6', 'claude-sonnet-5-6', 'claude-haiku-5-5', 'claude-fable-5-2', 'claude-opus-5-5', 'claude-sonnet-5',
  ])
  // Some families only, and fewer than six models.
  assert.deepEqual(named('claude-haiku-4-5', 'claude-sonnet-4-6', 'claude-haiku-5-5', 'claude-sonnet-5'), [
    'claude-haiku-5-5', 'claude-sonnet-5', 'claude-sonnet-4-6', 'claude-haiku-4-5',
  ])
  assert.deepEqual(named('claude-sonnet-5'), ['claude-sonnet-5'])
  assert.deepEqual(named(), [])
})

test('the sample command order ignores the date in a model ID', () => {
  assert.deepEqual(named('claude-opus-4-20250514', 'claude-opus-4-5-20251101', 'claude-opus-4-6', 'claude-sonnet-4-5-20250929'), [
    'claude-opus-4-6', 'claude-sonnet-4-5-20250929', 'claude-opus-4-5-20251101', 'claude-opus-4-20250514',
  ])
})

test('models without a known family or version come last in the sample command, in the order sent', () => {
  assert.deepEqual(named('zeta-1', 'claude-opus-latest', 'claude-haiku-4-5', 'claude-other-9', 'claude-opus-5-5'), [
    'claude-opus-5-5', 'claude-haiku-4-5', 'zeta-1', 'claude-opus-latest', 'claude-other-9',
  ])
})

test('model IDs become names, and an unknown form stays as it is', () => {
  assert.equal(parseModel('claude-opus-4-5-20251101')?.title, 'Claude Opus 4.5')
  assert.equal(parseModel('claude-sonnet-5')?.title, 'Claude Sonnet 5')
  assert.equal(parseModel('claude-opus-4-20250514')?.title, 'Claude Opus 4')
  assert.equal(parseModel('gpt-x'), null)
  // The featured cards find their score by this name.
  for (const { id } of FEATURED) assert.ok(INTELLIGENCE.some(({ model }) => model === parseModel(id)?.title), id)
})
