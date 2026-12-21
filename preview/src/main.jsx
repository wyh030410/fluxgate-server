import React, { useEffect, useState } from 'react'
import { createRoot } from 'react-dom/client'
import logo from '../../web/brand/logo.svg'
import { sitePriceStatus } from './pricing.js'
import { pricingRequest } from './pricing-client.js'
import './style.css'
import './home.css'
import './plaza-status.css'
import '../../web/plaza/plaza.js'
import './legacy-live-fixture.js'

const base = '/preview/'
const legacy = { home: '/home.html', models: '/models.html', docs: '/docs.html' }
const download = '/download/Fluxgate-Setup-0.6.3-r3-x64.exe'
const curl = `curl https://fluxgate.tech/v1/chat/completions \\
  -H "Authorization: Bearer $FLUXGATE_API_KEY" \\
  -H "Content-Type: application/json" \\
  -d '{"model":"MODEL_ID","messages":[{"role":"user","content":"Hello"}]}'`

function Copy({ value }) { const [state, setState] = useState(''); const copy = async () => { try { if (!navigator.clipboard?.writeText) throw new Error('clipboard unavailable'); await navigator.clipboard.writeText(value); setState('已复制') } catch { setState('复制失败，请手动复制') }; window.setTimeout(() => setState(''), 1600) }; return <button className="copy" onClick={copy} aria-live="polite">{state || '复制'}</button> }
function Nav() { return <header><a className="brand" href={base}><img src={logo} alt="" />Fluxgate <small>PUBLIC PREVIEW</small></a><nav><a href={base + 'models.html'}>模型广场</a><a href={base + 'docs.html'}>文档</a><a href="/login">登录</a><a className="navCta" href="/sign-up">注册</a></nav></header> }
function sourceLabel(record) { return sitePriceStatus(record).label }
function PricingStatus() { const [state, setState] = useState({ message: '正在读取后台计价状态…', rows: [] }); useEffect(() => { let alive = true; pricingRequest().then(payload => { if (alive) setState({ message: payload.data.length ? '后台计价已读取。以下旧广场逐格显示实际分组和档位。' : '后台未返回模型；本站价格与公开溢价均不展示。', rows: payload.data }) }).catch(error => alive && setState({ message: error.message === '请求超时' ? '后台计价请求超时；本站价格与公开溢价均不展示。' : error.message === 'HTTP 500' ? '后台计价读取失败：HTTP 500；本站价格与公开溢价均不展示。' : error.message === 'HTTP 504' ? '后台计价读取失败：HTTP 504；本站价格与公开溢价均不展示。' : '后台计价不可用；本站价格与公开溢价均不展示。', rows: [] })); return () => { alive = false } }, []); return <aside className="pricingStatus" aria-live="polite"><p>{state.message}</p>{state.rows.length > 0 && <ul>{state.rows.map(row => <li key={row.model_name}><code>{row.model_name}</code>：{sourceLabel(row)}</li>)}</ul>}<small>官方参考仅作基础档输入/输出同口径比较；缓存读与各缓存写档位只展示，不参与公开比较。</small></aside> }
function Plaza() { return <main className="section plaza"><p className="eyebrow">MODEL PLAZA</p><h1>模型 ID 与价格来源。</h1><PricingStatus /><section data-legacy-plaza aria-label="模型价格表"><p className="muted">正在加载逐模型、分组和缓存档位…</p></section></main> }
function Docs() { return <main className="section"><p className="eyebrow">DOCUMENTATION</p><h1>原站 API 请求示例。</h1><p className="muted">替换 <code>$FLUXGATE_API_KEY</code> 与 <code>MODEL_ID</code> 后调用原站 API。不要把公开目录价格当作本站报价。</p><div className="codePanel"><div><span>POST</span><code>/v1/chat/completions</code><Copy value={curl} /></div><pre>{curl}</pre></div><p><a href={legacy.docs + '#start'}>旧文档锚点</a></p></main> }
function AppMock() { return <div className="appMock" role="img" aria-label="Fluxgate 客户端界面示意图"><div className="appBar"><span>● ● ●</span><b>Fluxgate 客户端</b><small>示意图</small></div><div className="appBody"><aside><strong>新建对话</strong><span>Claude 对话</span><span>今天</span></aside><div className="appWait"><i /><p>正在连接模型…</p><small>登录后即可开始对话</small></div></div></div> }
function Home() { return <main><section className="hero"><div className="beams"><i /><i /><i /></div><div className="heroInner"><p className="eyebrow">ONE GATE · MANY MODELS</p><h1><span>Claude 对话</span> 与 API 接入</h1><p className="lede">Fluxgate 是按用量计费的 Claude API 网关。用 Windows 客户端登录即可对话，也可通过 API 密钥接入 Claude Code 或自己的应用。</p><div className="actions"><a className="primary" href={base + 'models.html'}>查看模型与价格</a><a className="secondary" href={base + 'docs.html'}>查看接入文档</a><a className="secondary" href={download} download>下载 Windows 版</a></div><p className="r3Note"><strong>Windows 0.6.3 r3</strong> 图片/视频创作功能已下线，历史素材仍可查看和打开。已安装 r1 或 r2 的用户可下载新版覆盖安装，原有会话和素材会保留。</p></div><AppMock /></section><section className="homeSection steps" id="steps"><p className="eyebrow">GET STARTED</p><h2>三步上手</h2><ol className="stepsList"><li><b>01</b><h3>下载客户端</h3><p><a href={download} download>下载 Windows 版</a>（0.6.3 r3）。macOS 版即将推出。</p></li><li><b>02</b><h3>登录账号</h3><p>用你在 Fluxgate 注册的账号登录，不用创建或填写 API Key。</p></li><li><b>03</b><h3>开始对话</h3><p>选择 Claude 模型，直接开始对话。</p></li></ol></section><section className="homeSection features" id="features"><p className="eyebrow">CLIENT</p><h2>客户端能做什么</h2><div className="featureGrid"><article className="featureCard"><h3>免配置</h3><p>不用填写 API Key 和 Base URL，登录账号就能用。</p><span>Windows 版已上线</span></article><article className="featureCard"><h3>账户余额</h3><p>在客户端里查看账户余额。</p><span>Windows 版已上线</span></article><article className="featureCard"><h3>对话记录</h3><p>保留你的对话，方便接着上次的内容继续。</p><span>Windows 版已上线</span></article><article className="featureCard"><h3>Windows 已支持，macOS 即将推出</h3><p>macOS 版推出后，使用同一个账号和余额。</p><span>macOS 版即将推出</span></article></div></section></main> }
function App() { const page = location.pathname.endsWith('models.html') ? <Plaza /> : location.pathname.endsWith('docs.html') ? <Docs /> : <Home />; return <><Nav />{page}<footer><a href={legacy.home}>旧首页</a> · <a href={legacy.models}>旧模型广场</a> · <a href={legacy.docs}>旧文档</a></footer></> }
createRoot(document.getElementById('root')).render(<App />)
