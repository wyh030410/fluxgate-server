import {
  billingMode,
  discountLabel,
  discountOf,
  extraOfficialTiers,
  formatCny,
  formatUsd,
  platformName,
  PRICE_FIELDS,
  pricedTiers,
  rateOf,
  unitOf,
  unitPrices,
  type Offer,
  type PlazaModel,
} from '../lib/plaza.ts'
import { FAMILY_TEXT, LATEST, parseModel } from '../lib/models.ts'
import { Copy } from './Copy.tsx'
import { Icon } from './Icon.tsx'

const EMBLEMS = { fable: 'crown', opus: 'gem', sonnet: 'note', haiku: 'leaf' } as const

const clock = (time: string) => time.replace(/^(\d{2}:\d{2}):00$/, '$1')

function TokenPrices({ offer }: { offer: Offer }) {
  const columns = pricedTiers(offer)
  if (!columns.length) return <p className="muted">暂无价格</p>
  const rows = PRICE_FIELDS.filter(([field]) => columns.some(({ tier }) => tier.prices[field] != null))
  const single = columns.length === 1 ? columns[0]! : null
  return (
    <>
      {single ? (
        <dl className="priceGrid">
          {rows.map(([field, label]) => (
            <div key={field}>
              <dt>{label}</dt>
              <dd>
                <b>{formatUsd(single.tier.prices[field])}</b>
                <small> / 1M</small>
                <span>
                  {formatCny(single.tier.prices[field])}
                  {single.official[field] != null && (
                    <>
                      {' '}
                      · 官方 <s>{formatUsd(single.official[field])}</s>
                    </>
                  )}
                </span>
              </dd>
            </div>
          ))}
        </dl>
      ) : (
      <table className="prices">
        <thead>
          <tr>
            <th scope="col">每 1M token</th>
            {columns.map(({ tier }) => (
              <th scope="col" key={tier.min}>
                {tier.label || '价格'}
              </th>
            ))}
          </tr>
        </thead>
        <tbody>
          {rows.map(([field, label]) => (
            <tr key={field}>
              <th scope="row">{label}</th>
              {columns.map(({ tier, official }) => (
                <td key={tier.min}>
                  <b>{formatUsd(tier.prices[field])}</b>
                  {tier.prices[field] != null && <span>{formatCny(tier.prices[field])}</span>}
                  {official[field] != null && <small>官方 {formatUsd(official[field])}</small>}
                </td>
              ))}
            </tr>
          ))}
        </tbody>
      </table>
      )}
      {single?.tier.label && <p className="note">适用范围：{single.tier.label} token。</p>}
      {columns.length > 1 && (
        <p className="note">
          {offer.model.long_context_basis === 'marginal'
            ? '长上下文：只有超出部分按更高档位计价。'
            : '长上下文：输入达到更高档位时，整次请求按该档计价。'}
        </p>
      )}
      {extraOfficialTiers(offer).map((tier) => (
        <p className="note" key={tier.min}>
          官方在 {tier.label} 另有档位：输入 {formatUsd(tier.prices.input_price)}，输出 {formatUsd(tier.prices.output_price)}。
        </p>
      ))}
    </>
  )
}

function UnitPrices({ offer }: { offer: Offer }) {
  const prices = unitPrices(offer)
  if (!prices.length) return <p className="muted">暂无价格</p>
  return (
    <p className="unitPrices">
      {prices.map(({ label, price }) => (
        <span key={label}>
          {label && `${label} `}
          <b>{formatUsd(price)}</b>（{formatCny(price)}）/ {unitOf(offer.model)}
        </span>
      ))}
    </p>
  )
}

function Surcharges({ model }: { model: PlazaModel }) {
  const time = model.time_pricing
  const efforts = Object.entries(model.pricing?.reasoning_effort_multipliers ?? {}).filter(([, value]) => value > 0)
  return (
    <>
      {time?.periods.map((period) => (
        <p className="note" key={period.start_time}>
          {time.weekdays_only && '周一至周五 '}
          {clock(period.start_time)}–{clock(period.end_time)}（{time.timezone}）价格 ×{period.multiplier}
        </p>
      ))}
      {efforts.length > 0 && (
        <p className="note">推理强度倍率：{efforts.map(([effort, value]) => `${effort} ×${value}`).join('，')}</p>
      )}
    </>
  )
}

interface Props {
  offer: Offer
  title: 'model' | 'group'
  picked: boolean
  pickable: boolean
  onPick: () => void
}

export function OfferCard({ offer, title, picked, pickable, onPick }: Props) {
  const { model, group } = offer
  const discount = discountLabel(discountOf(offer))
  const known = parseModel(model.name)
  return (
    <article className={`offer ${known?.family ?? 'other'}${picked ? ' picked' : ''}`}>
      <div className="offerHead">
        <span className="emblem">
          <Icon name={known ? EMBLEMS[known.family] : 'terminal'} />
        </span>
        <div>
          <h3>
            {title === 'group' ? group.name : (known?.title ?? model.name)}
            {title === 'model' && LATEST.includes(model.name) && <span className="new">最新</span>}
          </h3>
          {title === 'model' && (
            <p className="offerId">
              <code>{model.name}</code>
              <Copy value={model.name} name={model.name} />
            </p>
          )}
        </div>
      </div>
      {title === 'model' && known && <p className="offerAbout">{FAMILY_TEXT[known.family]}</p>}
      <p className="tags">
        {model.platform !== group.platform && <span>{platformName(model.platform)}</span>}
        {discount && <span className="discount">{discount}</span>}
        <span>倍率 ×{rateOf(offer)}</span>
      </p>
      {billingMode(model) === 'token' ? <TokenPrices offer={offer} /> : <UnitPrices offer={offer} />}
      <Surcharges model={model} />
      <label className="pick">
        <input type="checkbox" checked={picked} disabled={!picked && !pickable} onChange={onPick} />
        加入对比
      </label>
    </article>
  )
}
