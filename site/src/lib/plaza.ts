import { api } from './api.ts'
import { CNY_PER_USD } from './price.ts'

// Response of GET /api/v1/model-plaza. Prices are USD per token (or per image /
// request) before the group multiplier; see model_plaza_handler.go in sub2api.
type Price = number | null | undefined

export interface TokenPrices {
  input_price?: Price
  output_price?: Price
  cache_read_price?: Price
  cache_write_price?: Price
  cache_write_1h_price?: Price
  cache_write_12h_price?: Price
}

export interface PriceInterval extends TokenPrices {
  min_tokens: number
  max_tokens: number | null
  tier_label?: string
  input_multiplier?: Price
  output_multiplier?: Price
  cache_write_multiplier?: Price
  cache_read_multiplier?: Price
  per_request_price?: Price
}

export interface ModelPricing extends TokenPrices {
  billing_mode: string
  per_request_price?: Price
  reasoning_effort_multipliers?: Record<string, number>
  intervals?: PriceInterval[] | null
}

export interface PlazaModel {
  name: string
  platform: string
  pricing: ModelPricing | null
  official_pricing: (TokenPrices & { intervals?: PriceInterval[] | null }) | null
  long_context_basis?: string
  time_pricing?: {
    timezone: string
    weekdays_only?: boolean
    periods: { start_time: string; end_time: string; multiplier: number }[]
  }
}

export interface PlazaGroup {
  id: number
  name: string
  description: string
  platform: string
  subscription_type: string
  rate_multiplier: number
  user_rate_multiplier?: number
  peak_rate_enabled: boolean
  peak_start: string
  peak_end: string
  peak_rate_multiplier: number
  is_exclusive: boolean
  image_rate_independent: boolean
  image_rate_multiplier: number
  video_rate_independent: boolean
  video_rate_multiplier: number
  models: PlazaModel[] | null
}

export interface Plaza {
  description: string
  groups: PlazaGroup[] | null
}

export const loadPlaza = (token?: string | null) => api<Plaza>('/model-plaza', { token })

/** One model as sold in one group. */
export interface Offer {
  key: string
  group: PlazaGroup
  model: PlazaModel
}

export const offersOf = (plaza: Plaza): Offer[] =>
  (plaza.groups ?? []).flatMap((group) =>
    (group.models ?? []).map((model) => ({ key: `${group.id}:${model.platform}:${model.name}`, group, model })),
  )

const FAMILIES = ['opus', 'sonnet', 'haiku']

/** Family and version in a model ID: claude-opus-4-5-20251101 is Opus 4.5. Null when the ID has another form. */
function familyVersion(name: string): { family: number; version: number } | null {
  const [, family, major, minor] = /^claude-(opus|sonnet|haiku)-(\d{1,2})(?:-(\d{1,2}))?(?:-\d{8})?$/.exec(name) ?? []
  return family ? { family: FAMILIES.indexOf(family), version: Number(major) * 100 + Number(minor ?? 0) } : null
}

/** The newest model of each family, then the others from new to old, then IDs with no known version as they came. */
function newestFirst(names: string[]): string[] {
  const known = names
    .flatMap((name) => {
      const parsed = familyVersion(name)
      return parsed ? [{ name, ...parsed }] : []
    })
    .sort((a, b) => b.version - a.version || a.family - b.family)
  const latest = known.filter((entry) => known.find(({ family }) => family === entry.family) === entry)
  return [...new Set([...latest, ...known].map(({ name }) => name).concat(names))]
}

/** Model names for the sample command. Others are left out: users paste the command into a shell. */
export const sampleModels = (plaza: Plaza): string[] =>
  newestFirst(offersOf(plaza).map(({ model }) => model.name).filter((name) => /^[A-Za-z0-9._:/-]+$/.test(name))).slice(0, 6)

export const PRICE_FIELDS = [
  ['input_price', '输入'],
  ['output_price', '输出'],
  ['cache_read_price', '缓存读取'],
  ['cache_write_price', '缓存写入（5 分钟）'],
  ['cache_write_1h_price', '缓存写入（1 小时）'],
  ['cache_write_12h_price', '缓存写入（12 小时）'],
] as const satisfies readonly (readonly [keyof TokenPrices, string])[]

export type PriceField = (typeof PRICE_FIELDS)[number][0]

export interface Tier {
  min: number
  label: string
  /** USD per million tokens. */
  prices: Record<PriceField, number | null>
}

const PER_MILLION = 1_000_000
const tidy = (value: number) => Number(value.toPrecision(10))

export const billingMode = (model: PlazaModel) => model.pricing?.billing_mode || 'token'

/** The multiplier that sub2api applies when it charges this offer. */
export function rateOf({ group, model }: Pick<Offer, 'group' | 'model'>): number {
  const mode = billingMode(model)
  if (mode === 'image' && group.image_rate_independent) return group.image_rate_multiplier
  if (mode === 'video' && group.video_rate_independent) return Math.max(0, group.video_rate_multiplier)
  return group.user_rate_multiplier ?? group.rate_multiplier
}

function tokenCount(value: number): string {
  if (value >= 1_000_000) return `${tidy(value / 1_000_000)}M`
  if (value >= 1_000) return `${tidy(value / 1_000)}K`
  return String(value)
}

export const tierLabel = (tier: Pick<PriceInterval, 'min_tokens' | 'max_tokens' | 'tier_label'>) =>
  tier.tier_label || (tier.max_tokens == null ? `>${tokenCount(tier.min_tokens)}` : `≤${tokenCount(tier.max_tokens)}`)

/** Interval prices are absolute, or relative to the base price (same rules as sub2api's utils/pricing.ts). */
function resolveInterval(interval: PriceInterval, base: TokenPrices): TokenPrices {
  const pick = (absolute: Price, multiplier: Price, fallback: Price): Price =>
    absolute ?? (fallback == null ? null : fallback * (multiplier ?? 1))
  const write = interval.cache_write_price
  const writeRate = interval.cache_write_multiplier
  return {
    input_price: pick(interval.input_price, interval.input_multiplier, base.input_price),
    output_price: pick(interval.output_price, interval.output_multiplier, base.output_price),
    cache_read_price: pick(interval.cache_read_price, interval.cache_read_multiplier, base.cache_read_price),
    cache_write_price: pick(write, writeRate, base.cache_write_price),
    cache_write_1h_price: interval.cache_write_1h_price ?? write ?? pick(null, writeRate, base.cache_write_1h_price),
    cache_write_12h_price:
      interval.cache_write_12h_price ??
      (base.cache_write_12h_price == null ? null : (write ?? pick(null, writeRate, base.cache_write_12h_price))),
  }
}

function toTiers(pricing: (TokenPrices & { intervals?: PriceInterval[] | null }) | null, rate: number): Tier[] {
  if (!pricing) return []
  const scale = (prices: TokenPrices) =>
    Object.fromEntries(
      PRICE_FIELDS.map(([field]) => {
        const value = prices[field]
        return [field, value == null ? null : tidy(value * rate * PER_MILLION)]
      }),
    ) as Tier['prices']
  const intervals = [...(pricing.intervals ?? [])].sort((a, b) => a.min_tokens - b.min_tokens)
  if (!intervals.length) return [{ min: 0, label: '', prices: scale(pricing) }]
  return intervals.map((interval) => ({
    min: interval.min_tokens,
    label: tierLabel(interval),
    prices: scale(resolveInterval(interval, pricing)),
  }))
}

const hasPrice = (tier: Tier) => PRICE_FIELDS.some(([field]) => tier.prices[field] != null)

/** What this offer costs per million tokens, one entry per long-context tier. Empty for non-token billing. */
export const paidTiers = (offer: Offer): Tier[] =>
  billingMode(offer.model) === 'token' ? toTiers(offer.model.pricing, rateOf(offer)).filter(hasPrice) : []

export const officialTiers = (model: PlazaModel): Tier[] => toTiers(model.official_pricing, 1).filter(hasPrice)

/** Per-image / per-request prices, one entry per size tier when there are several. */
export function unitPrices(offer: Offer): { label: string; price: number }[] {
  const { pricing } = offer.model
  if (!pricing || billingMode(offer.model) === 'token') return []
  const rate = rateOf(offer)
  const sized = (pricing.intervals ?? []).flatMap((interval) =>
    interval.per_request_price == null
      ? []
      : [{ label: tierLabel(interval), price: tidy(interval.per_request_price * rate) }],
  )
  if (sized.length) return sized
  return pricing.per_request_price == null ? [] : [{ label: '', price: tidy(pricing.per_request_price * rate) }]
}

export const unitOf = (model: PlazaModel) => (billingMode(model) === 'image' ? '张' : '次')

/** At least two decimals, and as many as the price needs: a small price is never rounded to zero. */
function formatMoney(symbol: string, value: number | null | undefined): string {
  if (value == null || !Number.isFinite(value)) return '—'
  const exact = tidy(value)
  if (exact !== 0 && Math.abs(exact) < 0.000001) return `${symbol}${exact}`
  const text = String(exact)
  const decimals = text.split('.')[1]?.length ?? 0
  return `${symbol}${decimals < 2 ? exact.toFixed(2) : text}`
}

export const formatUsd = (usd: number | null | undefined) => formatMoney('$', usd)

/** A price in US dollars of balance, in yuan. */
export const formatCny = (usd: number | null | undefined, rate = CNY_PER_USD) =>
  formatMoney('¥', usd == null ? null : usd * rate)

export interface PricedTier {
  tier: Tier
  /** The official prices of the same tier, only where this offer costs less: a price that is not lower is not compared. */
  official: Tier['prices']
}

/** The official tier that starts at the same length as a paid one. */
const officialFor = (official: Tier[], tier: Tier, index: number) =>
  official.find((entry) => entry.min === tier.min) ?? (index === 0 ? official[0] : undefined)

/** Pairs each paid tier with the official tier that starts at the same length. */
export function pricedTiers(offer: Offer): PricedTier[] {
  const official = officialTiers(offer.model)
  return paidTiers(offer).map((tier, index) => {
    const match = officialFor(official, tier, index)
    const prices = Object.fromEntries(
      PRICE_FIELDS.map(([field]) => {
        const [paid, reference] = [tier.prices[field], match?.prices[field]]
        return [field, paid != null && reference != null && paid < reference ? reference : null]
      }),
    ) as Tier['prices']
    return { tier, official: prices }
  })
}

/** Official tiers that start where this offer has none. Empty when the base input price is not lower than the official one. */
export function extraOfficialTiers(offer: Offer): Tier[] {
  const paid = pricedTiers(offer)
  if (paid[0]?.official.input_price == null) return []
  return officialTiers(offer.model).slice(1).filter((entry) => !paid.some(({ tier }) => tier.min === entry.min))
}

/**
 * The share of the official price that this offer costs (0.3 = 30%), which is the group multiplier when sub2api's
 * base price is the official one. Null unless every price with an official counterpart has this same share, below 1.
 */
export function discountOf(offer: Offer): number | null {
  const official = officialTiers(offer.model)
  const shares = paidTiers(offer).flatMap((tier, index) => {
    const match = officialFor(official, tier, index)
    return PRICE_FIELDS.flatMap(([field]) => {
      const [paid, reference] = [tier.prices[field], match?.prices[field]]
      return paid != null && reference ? [Number((paid / reference).toFixed(4))] : []
    })
  })
  const share = shares[0]
  return share && share < 1 && shares.every((other) => other === share) ? share : null
}

/** The discount that holds for every offer at any time of day, or null when there is none. */
export function plazaDiscount(plaza: Plaza | null): number | null {
  const offers = plaza ? offersOf(plaza) : []
  const share = offers[0] ? discountOf(offers[0]) : null
  const same = offers.every((offer) => discountOf(offer) === share && !offer.group.peak_rate_enabled && !offer.model.time_pricing)
  return same ? share : null
}

/** 0.3 in Chinese is "3 parts of 10"; whole parts are written as a Chinese numeral. */
export function discountLabel(share: number | null): string | null {
  if (share == null) return null
  const parts = tidy(share * 10)
  return `官方价${'一二三四五六七八九'[parts - 1] ?? `${parts} `}折`
}

export const discountLabelEn = (share: number | null) => (share == null ? null : `${tidy(share * 100)}% of official price`)

export interface CompareRow {
  label: string
  cells: (string | null)[]
  /** Index of every cell holding the lowest price; empty when there is nothing to rank. */
  best: number[]
}

/** Rows of the comparison dialog. Rows without any value are left out. */
export function compareRows(offers: Offer[]): CompareRow[] {
  const text = (label: string, cells: (string | null)[]): CompareRow => ({ label, cells, best: [] })
  const money = (label: string, values: (number | null | undefined)[]): CompareRow => {
    const known = values.filter((value): value is number => value != null)
    const lowest = Math.min(...known)
    const ranked = known.length > 1 && lowest !== Math.max(...known)
    return {
      label,
      cells: values.map((value) => (value == null ? null : `${formatUsd(value)}\n${formatCny(value)}`)),
      best: ranked ? values.flatMap((value, index) => (value === lowest ? [index] : [])) : [],
    }
  }

  const officialText = (offer: Offer, field: PriceField) => {
    const price = pricedTiers(offer)[0]?.official[field]
    return price == null ? null : formatUsd(price)
  }

  const tiers = offers.map(paidTiers)
  const units = offers.map(unitPrices)
  // The first tier is the base price; later tiers are matched by where they start.
  const starts = [...new Set(tiers.flatMap((list) => list.slice(1).map((tier) => tier.min)))].sort((a, b) => a - b)
  const unitLabels = [...new Set(units.flatMap((list) => list.map((unit) => unit.label)))]

  const rows = [
    text('计费方式', offers.map(({ model }) => (billingMode(model) === 'token' ? '按 token' : `按${unitOf(model)}`))),
    text('分组倍率', offers.map((offer) => `×${tidy(rateOf(offer))}`)),
    text('基础档范围', tiers.map((list) => list[0]?.label || null)),
    ...PRICE_FIELDS.map(([field, label]) => money(`${label} / 1M`, tiers.map((list) => list[0]?.prices[field]))),
    ...starts.flatMap((start) => {
      const at = tiers.map((list) => list.slice(1).find((tier) => tier.min === start))
      return [
        text('长上下文档位', at.map((tier) => tier?.label ?? null)),
        ...PRICE_FIELDS.map(([field, label]) =>
          money(`${label} / 1M（>${tokenCount(start)}）`, at.map((tier) => tier?.prices[field])),
        ),
      ]
    }),
    ...unitLabels.map((label) =>
      money(label ? `单价（${label}）` : '单价', units.map((list) => list.find((unit) => unit.label === label)?.price)),
    ),
    text('官方输入 / 1M', offers.map((offer) => officialText(offer, 'input_price'))),
    text('官方输出 / 1M', offers.map((offer) => officialText(offer, 'output_price'))),
    text('折扣', offers.map((offer) => discountLabel(discountOf(offer)))),
  ]
  return rows.filter((row) => row.cells.some((cell) => cell != null))
}

export const PLATFORM_NAMES: Record<string, string> = {
  anthropic: 'Claude',
  openai: 'OpenAI',
  gemini: 'Gemini',
  grok: 'Grok',
  antigravity: 'Antigravity',
  composite: '混合',
}
export const platformName = (platform: string) => PLATFORM_NAMES[platform] ?? platform
