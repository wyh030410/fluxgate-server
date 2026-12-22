import {
  billingMode,
  formatUsd,
  officialSaving,
  officialTiers,
  paidTiers,
  platformName,
  PRICE_FIELDS,
  rateOf,
  savingLabel,
  unitOf,
  unitPrices,
  type Offer,
  type PlazaModel,
} from '../lib/plaza.ts'
import { Copy } from './Copy.tsx'

const clock = (time: string) => time.replace(/^(\d{2}:\d{2}):00$/, '$1')

function TokenPrices({ offer }: { offer: Offer }) {
  const paid = paidTiers(offer)
  const official = officialTiers(offer.model)
  if (!paid.length) return <p className="muted">暂无价格</p>
  // Pair each paid tier with the official tier that starts at the same length.
  const columns = paid.map((tier, index) => ({
    tier,
    official: official.find((entry) => entry.min === tier.min) ?? (index === 0 ? official[0] : undefined),
  }))
  const unmatched = official.filter((entry) => !columns.some((column) => column.official === entry))
  const rows = PRICE_FIELDS.filter(([field]) => columns.some(({ tier }) => tier.prices[field] != null))
  return (
    <>
      <table className="prices">
        <thead>
          <tr>
            <th scope="col">美元 / 1M token</th>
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
              {columns.map(({ tier, official: reference }) => (
                <td key={tier.min}>
                  <b>{formatUsd(tier.prices[field])}</b>
                  {reference?.prices[field] != null && <small>官方 {formatUsd(reference.prices[field])}</small>}
                </td>
              ))}
            </tr>
          ))}
        </tbody>
      </table>
      {paid.length > 1 && (
        <p className="note">
          {offer.model.long_context_basis === 'marginal'
            ? '长上下文：只有超出部分按更高档位计价。'
            : '长上下文：输入达到更高档位时，整次请求按该档计价。'}
        </p>
      )}
      {unmatched.map((tier) => (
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
          <b>{formatUsd(price)}</b> / {unitOf(offer.model)}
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
  const saving = savingLabel(officialSaving(offer))
  return (
    <article className={picked ? 'offer picked' : 'offer'}>
      <div className="offerHead">
        <h3>{title === 'model' ? <code>{model.name}</code> : group.name}</h3>
        {title === 'model' && <Copy value={model.name} name={model.name} />}
        <label className="pick">
          <input type="checkbox" checked={picked} disabled={!picked && !pickable} onChange={onPick} />
          对比
        </label>
      </div>
      <p className="tags">
        {model.platform !== group.platform && <span>{platformName(model.platform)}</span>}
        <span>倍率 ×{rateOf(offer)}</span>
        {saving && <span>{saving}</span>}
      </p>
      {billingMode(model) === 'token' ? <TokenPrices offer={offer} /> : <UnitPrices offer={offer} />}
      <Surcharges model={model} />
    </article>
  )
}
