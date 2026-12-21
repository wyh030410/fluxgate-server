import React, { useEffect, useState } from 'react'
import { createRoot } from 'react-dom/client'
import logo from '../../web/brand/logo.svg'
import ReactBitsBeams from './ReactBitsBeams.jsx'
import './style.css'
import './plaza-status.css'
import './react-bits.css'
import '../../web/plaza/plaza.js'
import './legacy-live-fixture.js'

const base = '/preview/'
const legacy = { home: '/home.html', models: '/models.html', docs: '/docs.html' }
const curl = `curl https://api.fluxgate.io/v1/chat/completions \\
  -H "Authorization: Bearer $FLUXGATE_API_KEY" \\
  -H "Content-Type: application/json" \\
  -d '{"model":"MODEL_ID","messages":[{"role":"user","content":"Hello"}]}'`

function Copy({ value }) {
  const [state, setState] = useState('')
  const copy = async () => {
    try {
      if (!navigator.clipboard?.writeText) throw new Error('clipboard unavailable')
      await navigator.clipboard.writeText(value)
      setState('已复制')
    } catch { setState('复制失败，请手动复制') }
    window.setTimeout(() => setState(''), 1600)
  }
  return <button className="copy" onClick={copy} aria-live="polite">{state || '复制'}</button>
}

function Nav() {
  return <header><a className="brand" href={base}><img src={logo} alt="" />Fluxgate <small>PUBLIC PREVIEW</small></a><nav><a href={base + 'models.html'}>模型广场</a><a href={base + 'docs.html'}>文档</a><a href="/login">登录</a><a className="navCta" href="/sign-up">注册</a></nav></header>
}

function sourceLabel(record) {
  const status = record?.pricing_config_status
  if (status === 'explicit' && record?.site_price == null) return '未定价（后台明确）'
  if (status === 'explicit' && Number.isFinite(record?.site_price)) return '显式本站价'
  if (status === 'fallback' && record?.fallback_source) return '兜底来源（不作为公开售价）'
  return '未知来源（不作为公开售价）'
}

function PricingStatus() {
  const [state, setState] = useState({ message: '正在读取后台计价状态…', rows: [] })
  useEffect(() => {
    let alive = true
    const timer = window.setTimeout(() => alive && setState({ message: '后台计价请求超时；本站价格与公开溢价均不展示。', rows: [] }), 8500)
    fetch('/api/pricing').then(async response => {
      if (!response.ok) throw new Error(`HTTP ${response.status}`)
      const payload = await response.json()
      if (!payload || !Array.isArray(payload.data)) throw new Error('empty')
      if (alive) setState({ message: payload.data.length ? '后台计价已读取。以下旧广场逐格显示实际分组和档位。' : '后台未返回模型；本站价格与公开溢价均不展示。', rows: payload.data.slice(0, 5) })
    }).catch(() => alive && setState({ message: '后台计价不可用；本站价格与公开溢价均不展示。', rows: [] }))
    return () => { alive = false; window.clearTimeout(timer) }
  }, [])
  return <aside className="pricingStatus" aria-live="polite"><p>{state.message}</p>{state.rows.length > 0 && <ul>{state.rows.map(row => <li key={row.model_name}><code>{row.model_name}</code>：{sourceLabel(row)}</li>)}</ul>}<small>官方参考仅作基础档输入/输出与缓存读、5m 写、1h 写的同口径比较；无对应参考价会明确显示，不以目录价代替本站售价。</small></aside>
}

function Plaza() {
  return <main className="section plaza"><p className="eyebrow">MODEL PLAZA</p><h1>模型 ID 与价格来源。</h1><PricingStatus /><section data-legacy-plaza aria-label="模型价格表"><p className="muted">正在加载逐模型、分组和缓存档位…</p></section></main>
}

function Docs() {
  return <main className="section"><p className="eyebrow">DOCUMENTATION</p><h1>原站 API 请求示例。</h1><p className="muted">替换 <code>$FLUXGATE_API_KEY</code> 与 <code>MODEL_ID</code> 后调用原站 API。不要把公开目录价格当作本站报价。</p><div className="codePanel"><div><span>POST</span><code>/v1/chat/completions</code><Copy value={curl} /></div><pre>{curl}</pre></div><p><a href={legacy.docs + '#start'}>旧文档锚点</a></p></main>
}

function Home() {
  return <main><section className="hero"><div className="beams"><i /><i /><i /></div><ReactBitsBeams /><div className="heroInner"><p className="eyebrow">ONE GATE · MANY MODELS</p><h1>把模型能力，<span>接进你的工作流。</span></h1><p className="lede">独立预览不改变控制台或切流。</p><div className="actions"><a className="primary" href={base + 'models.html'}>浏览模型</a><a className="secondary" href={base + 'docs.html'}>查看文档</a></div></div></section><section className="section"><h2>Windows 客户端</h2><p>0.6.3 r3 图片/视频创作功能已下线，历史素材仍可查看和打开。</p><a className="primary" href="/download/Fluxgate-Setup-0.6.3-r3-x64.exe" download>下载 Windows 版</a></section></main>
}

function App() {
  const page = location.pathname.endsWith('models.html') ? <Plaza /> : location.pathname.endsWith('docs.html') ? <Docs /> : <Home />
  return <><Nav />{page}<footer><a href={legacy.home}>旧首页</a> · <a href={legacy.models}>旧模型广场</a> · <a href={legacy.docs}>旧文档</a></footer></>
}

createRoot(document.getElementById('root')).render(<App />)
