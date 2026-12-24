import { useMemo, useState } from 'react'
import { Compare } from '../components/Compare.tsx'
import { Copy } from '../components/Copy.tsx'
import { ClientHint } from '../components/ClientDownload.tsx'
import { Icon, Mascot } from '../components/Icon.tsx'
import { Pet } from '../components/Pet.tsx'
import { Benchmarks } from '../components/Benchmarks.tsx'
import { Featured } from '../components/Featured.tsx'
import { OfferCard } from '../components/OfferCard.tsx'
import { useDiscountDescription } from '../description.ts'
import { ApiError } from '../lib/api.ts'
import { apiOrigin, consolePaths, pages } from '../lib/links.ts'
import {
  discountLabel, formatCny, formatUsd, newestFirst, offersOf, paidTiers, plazaDiscount, platformName, type Offer, type Plaza, type PlazaGroup,
} from '../lib/plaza.ts'
import { parseModel } from '../lib/models.ts'
import { CNY_PER_USD } from '../lib/price.ts'
import { mount } from '../mount.tsx'
import { useSite } from '../session.tsx'

const MAX_PICKS = 6
const PET_LINES = ['勾选「对比」，两个以上就能比价格。', '模型名旁边可以一键复制。', '把我拎起来试试？']

function GroupHead({ group }: { group: PlazaGroup }) {
  const { settings } = useSite()
  return (
    <header>
      <h2>{group.name}</h2>
      <p className="tags">
        <span>{platformName(group.platform)}</span>
        {group.user_rate_multiplier != null && group.user_rate_multiplier !== group.rate_multiplier && (
          <span>你的专属倍率 ×{group.user_rate_multiplier}（默认 ×{group.rate_multiplier}）</span>
        )}
        {group.is_exclusive && <span>专属分组</span>}
        {group.subscription_type === 'subscription' && <span>订阅分组</span>}
      </p>
      {group.description && <p className="muted">{group.description}</p>}
      {group.peak_rate_enabled && (
        <p className="note">
          高峰时段 {group.peak_start}–{group.peak_end}
          {settings?.server_timezone && `（${settings.server_timezone}）`}在下列价格上再 ×{group.peak_rate_multiplier}。
        </p>
      )}
    </header>
  )
}

function lowestInput(offer: Offer): number {
  return paidTiers(offer)[0]?.prices.input_price ?? Number.POSITIVE_INFINITY
}

function Catalog({ plaza }: { plaza: Plaza }) {
  const offers = useMemo(() => {
    const all = offersOf(plaza)
    const order = newestFirst(all.map(({ model }) => model.name))
    return all.sort((a, b) => order.indexOf(a.model.name) - order.indexOf(b.model.name))
  }, [plaza])
  const [query, setQuery] = useState('')
  const [platform, setPlatform] = useState('')
  const [view, setView] = useState<'group' | 'model'>('group')
  const [picks, setPicks] = useState<string[]>([])
  const [comparing, setComparing] = useState(false)

  const platforms = [...new Set(offers.map(({ model }) => model.platform))].sort()
  const needle = query.trim().toLowerCase()
  const visible = offers.filter(
    ({ model, group }) =>
      (!platform || model.platform === platform) &&
      (!needle || model.name.toLowerCase().includes(needle) || parseModel(model.name)?.title.toLowerCase().includes(needle) || group.name.toLowerCase().includes(needle)),
  )

  const sections = new Map<string, Offer[]>()
  for (const offer of visible) {
    const key = view === 'group' ? String(offer.group.id) : offer.model.name
    sections.set(key, [...(sections.get(key) ?? []), offer])
  }
  if (view === 'model') for (const list of sections.values()) list.sort((a, b) => lowestInput(a) - lowestInput(b))

  const picked = picks.flatMap((key) => offers.find((offer) => offer.key === key) ?? [])
  const togglePick = (key: string) => {
    const next = picks.includes(key) ? picks.filter((pick) => pick !== key) : [...picks, key]
    setPicks(next)
    if (next.length < 2) setComparing(false)
  }

  if (!offers.length) return <p className="state">目前没有公开的模型价格。</p>
  const discount = discountLabel(plazaDiscount(plaza))
  return (
    <>
      <section className="stage" aria-label="在售模型">
        <p className="stageKicker" aria-hidden="true">MODEL PLAZA</p>
        <h2>{platforms.length} 家厂商 · {new Set(offers.map(({ model }) => model.name)).size} 个模型</h2>
        <p className="muted">选好模型，看分组和价格</p>
        <div className="stageCards">
          {platforms.map((name) => (
            <a className="vendorCard" key={name} href="#prices" onClick={() => {
              setQuery('')
              setPlatform(platforms.length > 1 ? name : '')
            }}>
              <span className="cardPet" aria-hidden="true" />
              <span className="cardPetals" aria-hidden="true" />
              <span className="cardText">
                <b>{platformName(name)}</b>
                <small>{new Set(offers.filter(({ model }) => model.platform === name).map(({ model }) => model.name)).size} 个模型</small>
                {discount && <em>{discount}</em>}
              </span>
            </a>
          ))}
        </div>
      </section>
      <section className="featuredModels">
        <h2 className="withIcon">
          <Icon name="crown" />
          主推模型
        </h2>
        <Featured plaza={plaza} />
      </section>
      <div className="filters centered" id="prices">
        <input type="search" value={query} onChange={(event) => setQuery(event.target.value)} placeholder="搜索模型或分组" aria-label="搜索模型或分组" />
        {platforms.length > 1 && (
          <select value={platform} onChange={(event) => setPlatform(event.target.value)} aria-label="平台">
            <option value="">全部平台</option>
            {platforms.map((name) => (
              <option key={name} value={name}>
                {platformName(name)}
              </option>
            ))}
          </select>
        )}
        <div className="segmented" role="group" aria-label="查看方式">
          <button type="button" aria-pressed={view === 'group'} onClick={() => setView('group')}>
            按分组
          </button>
          <button type="button" aria-pressed={view === 'model'} onClick={() => setView('model')}>
            按模型
          </button>
        </div>
      </div>
      {!visible.length && <p className="state"><Mascot mood="sad" />没有匹配的模型。</p>}
      {[...sections].map(([key, list]) => (
        <section className="offerGroup" key={`${view}:${key}`}>
          {view === 'group' ? (
            <GroupHead group={list[0]!.group} />
          ) : (
            <header className="modelHead">
              <h2>
                <code>{key}</code>
              </h2>
              <Copy value={key} name={key} />
            </header>
          )}
          <div className="offers">
            {list.map((offer) => (
              <OfferCard
                key={offer.key}
                offer={offer}
                title={view === 'group' ? 'model' : 'group'}
                picked={picks.includes(offer.key)}
                pickable={picks.length < MAX_PICKS}
                onPick={() => togglePick(offer.key)}
              />
            ))}
          </div>
        </section>
      ))}
      {picked.length > 0 && (
        <div className="tray" role="region" aria-label="已选对比项">
          <span>
            已选 {picked.length} / {MAX_PICKS}
          </span>
          <button type="button" className="textButton" onClick={() => setPicks([])}>
            清空
          </button>
          <button type="button" className="button primary small" disabled={picked.length < 2} onClick={() => setComparing(true)}>
            {picked.length < 2 ? '再选一个' : '开始对比'}
          </button>
        </div>
      )}
      {comparing && picked.length > 1 && (
        <Compare offers={picked} onRemove={togglePick} onClose={() => setComparing(false)} />
      )}
    </>
  )
}

function PlazaState() {
  const { plaza, plazaError: error, reloadPlaza } = useSite()
  const share = plazaDiscount(plaza)
  const discount = discountLabel(share)
  useDiscountDescription(discount)

  if (plaza) {
    return (
      <>
        {share != null && (
          <p className="plazaDiscount">
            <strong>全部模型{discount}</strong>
            <span>
              例如官方价 {formatUsd(10)} 的用量，实收 {formatUsd(10 * share)} 余额，约人民币 {formatCny(10 * share)}。
            </span>
          </p>
        )}
        {plaza.description?.trim() && <p className="plazaDescription">{plaza.description}</p>}
        <Catalog plaza={plaza} />
      </>
    )
  }
  if (!error) return <p className="state" role="status"><Mascot mood="work" />正在读取模型价格…</p>
  if (error instanceof ApiError && error.status === 404) return <p className="state"><Mascot mood="sleep" />模型广场暂未开放。</p>
  if (error instanceof ApiError && error.status === 401) {
    return (
      <p className="state">
        登录后可以查看模型价格。<a href={consolePaths.login}>去登录</a>
      </p>
    )
  }
  return (
    <p className="state" role="alert">
      <Mascot mood="sad" />
      模型价格读取失败{error instanceof ApiError && error.status ? `（HTTP ${error.status}）` : ''}。
      <button type="button" className="button small" onClick={reloadPlaza}>
        重试
      </button>
    </p>
  )
}

function Models() {
  return (
    <main className="page">
      <h1 className="withIcon">
        <Icon name="price" />
        模型广场
      </h1>
      <p className="lede">
        价格以美元计，已包含分组倍率。人民币价按 1 美元余额 = {CNY_PER_USD} 元人民币折算。可用模型取决于密钥所在的分组，实际扣费以控制台的使用记录为准。
      </p>
      <p className="actions">
        <a className="button primary" href={pages.docs}>
          查看接入文档
        </a>
      </p>
      <ClientHint />
      <PlazaState />
      <section className="bench" id="bench">
        <h2 className="withIcon">
          <Icon name="trophy" />
          跑分对比
        </h2>
        <Benchmarks />
      </section>
      <section className="endpoints">
        <h2>API 接口地址</h2>
        <dl>
          <div>
            <dt>Claude Code</dt>
            <dd>
              <code>{apiOrigin}</code>
              <Copy value={apiOrigin} name="Claude Code 接口地址" />
            </dd>
          </div>
        </dl>
        <p className="muted">
          目前只支持 Claude Code，接入方法和原因见<a href={pages.docs}>文档</a>。
        </p>
      </section>
      <Pet lines={PET_LINES} />
    </main>
  )
}

mount(<Models />)
