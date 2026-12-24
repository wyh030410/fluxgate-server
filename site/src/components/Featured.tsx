import { discountLabel, discountOf, formatUsd, offersOf, pricedTiers, type Offer, type Plaza } from '../lib/plaza.ts'
import { FAMILY_TEXT, FEATURED, INTELLIGENCE, parseModel } from '../lib/models.ts'
import { Copy } from './Copy.tsx'

function Price({ offers }: { offers: Offer[] }) {
  const [best] = offers
    .flatMap((offer) => {
      const [first] = pricedTiers(offer)
      return first?.tier.prices.input_price == null ? [] : [{ offer, ...first }]
    })
    .sort((a, b) => a.tier.prices.input_price! - b.tier.prices.input_price!)
  if (!best) return null
  const discount = discountLabel(discountOf(best.offer))
  return (
    <>
      <dl className="featuredPrice">
        {([['input_price', '输入'], ['output_price', '输出']] as const).map(([field, label]) => (
          <div key={field}>
            <dt>{label}</dt>
            <dd>
              <b>{formatUsd(best.tier.prices[field])}</b>
              {best.official[field] != null && (
                <span>
                  官方 <s>{formatUsd(best.official[field])}</s>
                </span>
              )}
            </dd>
          </div>
        ))}
      </dl>
      <p className="featuredFoot">
        每 1M token{discount && <span className="tag">{discount}</span>}
      </p>
    </>
  )
}

/** The newest models, large. Without a plaza the cards name no price and say nothing about sale. */
export function Featured({ plaza }: { plaza: Plaza | null | undefined }) {
  const offers = plaza ? offersOf(plaza) : []
  return (
    <div className="featured">
      {FEATURED.map(({ id, family, badge }) => {
        const title = parseModel(id)!.title
        const sold = offers.filter(({ model }) => model.name === id)
        const score = INTELLIGENCE.find(({ model }) => model === title)?.score
        return (
          <article className={`featuredCard ${family}`} key={id}>
            <div className="scene" aria-hidden="true">
              <span className="scenePet" />
            </div>
            <span className="badge">{badge}</span>
            <div className="featuredBody">
              <h3>{title}</h3>
              <p>{FAMILY_TEXT[family]}</p>
              {score != null && (
                <p className="featuredScore">
                  综合智能指数 <b>{score}</b>
                </p>
              )}
              {sold.length > 0 ? (
                <>
                  <Price offers={sold} />
                  <p className="featuredId">
                    <code>{id}</code>
                    <Copy value={id} name={id} />
                  </p>
                </>
              ) : (
                plaza && <p className="soon">Fluxgate 暂未上架</p>
              )}
            </div>
          </article>
        )
      })}
    </div>
  )
}
