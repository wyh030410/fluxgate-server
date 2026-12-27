// Joins the console (sub2api, not changed) to the public site: always dark, ways back to the site, how to top up,
// first steps for a new customer, and the share of the input that came from the cache. nginx adds this file to the
// console's pages. It sends nothing: the figures are read from answers the console has just asked for itself, and the
// one file it reads says which Windows client is published.
(() => {
  const CONTACT = 'wyh17808353591'
  const PUBLIC = location.hostname === 'fluxgate.tech'
  try { localStorage.setItem('theme', 'dark') } catch { /* storage is blocked */ }
  document.documentElement.classList.add('dark')

  const zh = () => !document.documentElement.lang || document.documentElement.lang.startsWith('zh')
  const make = (tag, props, ...children) => { const node = Object.assign(document.createElement(tag), props); node.append(...children); return node }
  const icon = (path) => {
    const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
    svg.setAttribute('viewBox', '0 0 24 24'); svg.setAttribute('aria-hidden', 'true')
    const line = document.createElementNS(svg.namespaceURI, 'path'); line.setAttribute('d', path)
    svg.append(line)
    return svg
  }
  const LINKS = [
    ['/', '网站首页', 'Home', 'M3 11 12 3l9 8M5 9.5V21h5v-6h4v6h5V9.5'],
    ['/models.html', '模型与价格', 'Models and prices', 'M4 4h7v7H4zM13 4h7v7h-7zM4 13h7v7H4zM13 13h7v7h-7z'],
    ['/docs.html', '接入文档', 'Docs', 'M5 3h11l3 3v15H5zM9 9h6M9 13h6M9 17h4'],
  ]
  // The home page is in Chinese only; the docs have the same section in English.
  const clientLink = () => [zh() ? '/#client' : '/docs.html#en-client', '下载客户端', 'Get the client', 'M12 3v11M7 10l5 5 5-5M4 20h16']

  // ---- The Windows client is named only while one is published. The rules are those of site/src/lib/client.ts.
  function isRelease(manifest) {
    const { version, file, sha256, size, date } = manifest ?? {}
    if (![version, file, sha256, date].every((value) => typeof value === 'string')) return false
    const day = /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/.test(date) ? new Date(`${date}T00:00:00Z`) : new Date(NaN)
    return /^[0-9]{1,4}(\.[0-9]{1,4}){2}$/.test(version) && /^Fluxgate-Setup-([0-9.]+)-x64\.exe$/.exec(file)?.[1] === version &&
      /^[0-9a-f]{64}$/.test(sha256) && Number.isSafeInteger(size) && size > 0 && size <= 4 * 1024 ** 3 &&
      !Number.isNaN(day.getTime()) && day.toISOString().startsWith(date)
  }
  /** `undefined` until the answer is there. */
  let client
  let asked = false
  async function askForClient() {
    if (asked) return
    asked = true
    let found = false
    try {
      const answer = await fetch('/client/latest.json', { cache: 'no-store', credentials: 'omit', redirect: 'error', signal: AbortSignal.timeout(5000) })
      const type = answer.headers.get('content-type')?.split(';')[0].trim().toLowerCase()
      const text = answer.ok && type === 'application/json' ? await answer.text() : ''
      found = text !== '' && text.length <= 4096 && isRelease(JSON.parse(text))
    } catch { /* no client is offered */ }
    client = found
    join()
  }

  // ---- Cache hit rate, by the formula of the console's own chart: cache reads / all input.
  let figures = null
  let balance = null
  const open = XMLHttpRequest.prototype.open
  XMLHttpRequest.prototype.open = function (method, url, ...rest) {
    if (/\/usage\/dashboard\/stats(\?|$)/.test(url)) this.addEventListener('load', () => {
      try {
        const answer = this.responseType === 'json' ? this.response : JSON.parse(this.responseText)
        if (this.status !== 200 || !answer?.data) return
        backToClientLogin()
        const part = (when) => {
          const [fresh, written, read] = ['input_tokens', 'cache_creation_tokens', 'cache_read_tokens'].map((name) => Number(answer.data[`${when}_${name}`]) || 0)
          return { read, all: fresh + written + read }
        }
        figures = { total: part('total'), today: part('today'), requests: Number(answer.data.total_requests) || 0, keys: Number(answer.data.total_api_keys) || 0, at: (figures?.at ?? 0) + 1 }
        join()
      } catch { /* the console shows its own error */ }
    })
    if (/\/auth\/me(\?|$)/.test(url)) this.addEventListener('load', () => {
      try {
        const answer = this.responseType === 'json' ? this.response : JSON.parse(this.responseText)
        if (this.status !== 200 || typeof answer?.data?.balance !== 'number') return
        balance = answer.data.balance
        join()
        backToClientLogin()
      } catch { /* the console shows its own error */ }
    })
    return open.call(this, method, url, ...rest)
  }
  // ---- Back to /connect.html after signing in for the desktop client (site/src/lib/clientLogin.ts sets the mark in this
  // tab). Only once an answer shows that somebody is signed in.
  function backToClientLogin() {
    try {
      const since = Number(sessionStorage.getItem('fg-client-login-return'))
      if (!since) return
      sessionStorage.removeItem('fg-client-login-return')
      if (Date.now() - since < 10 * 60_000) location.replace('/connect.html')
    } catch { /* storage is blocked */ }
  }
  const percent = ({ read, all }) => (all ? `${(Math.floor((read / all) * 1000) / 10).toFixed(1)}%` : '—')
  const short = (n) => (n >= 1e9 ? `${(n / 1e9).toFixed(2)}B` : n >= 1e6 ? `${(n / 1e6).toFixed(2)}M` : n >= 1e3 ? `${(n / 1e3).toFixed(1)}K` : String(n))

  function cacheCard(language) {
    const say = (chinese, english) => (language === 'zh' ? chinese : english)
    const { total, today } = figures
    const share = total.all ? total.read / total.all : 0
    const bar = make('div', { className: 'fg-bar' }, ...Array.from({ length: 20 }, (_, i) => make('i', { className: i < Math.round(share * 20) ? 'on' : '' })))
    bar.setAttribute('aria-hidden', 'true')
    const fact = (label, value) => make('div', {}, make('dt', { textContent: label }), make('dd', { textContent: value }))
    const card = make('section', { className: 'fg-cache' },
      make('div', { className: 'fg-rate' },
        make('h2', { textContent: say('缓存命中率', 'Cache hit rate') }),
        make('strong', { textContent: percent(total) })),
      make('div', { className: 'fg-detail' }, bar,
        make('dl', {},
          fact(say('今日命中率', 'Today'), percent(today)),
          fact(say('累计从缓存读取', 'Read from cache'), `${short(total.read)} Token`),
          fact(say('累计输入', 'All input'), `${short(total.all)} Token`)),
        make('p', { textContent: total.all
          ? say('命中缓存的输入按更低的缓存价计费，命中率越高越省钱。', 'Input read from the cache is billed at the lower cache price.')
          : say('还没有用量。用 Claude Code 发出第一条消息后，这里会显示命中率。', 'No usage yet. The rate appears after your first message in Claude Code.') })))
    card.dataset.state = language + figures.at
    return card
  }

  // ---- First steps, until the first request has been made.
  function guide(language) {
    const say = (chinese, english) => (language === 'zh' ? chinese : english)
    const topUp = make('button', { type: 'button', textContent: say('联系充值', 'Top up') })
    topUp.onclick = openContact
    const pay = [balance > 0, say('充值余额', 'Add balance'), say('加开发者微信，告诉对方登录邮箱和要充多少。', 'Add the developer on WeChat; give your sign-in email and the amount.'), topUp]
    const docs = () => make('a', { href: say('/docs.html#claude', '/docs.html#en-claude'), textContent: say('看接入文档', 'Read the docs') })
    const steps = client ? [
      pay,
      [false, say('下载 Windows 客户端', 'Get the Windows client'), say('要装在 Windows 10 或 11 的电脑上。不用自己创建密钥。', 'It runs on a computer with Windows 10 or 11. You need no key of your own.'), make('a', { href: clientLink()[0], textContent: say('去下载', 'Download') })],
      [false, say('登录并开始对话', 'Sign in and chat'), say('打开客户端，点「Log in」，在浏览器中登录，然后发出第一条消息。', 'Open the client, click "Log in", sign in with the browser and send your first message.')],
    ] : [
      pay,
      [figures.keys > 0, say('创建 API 密钥', 'Create an API key'), say('点「创建密钥」，分组选 Claude 模型所在的分组。', 'Create a key in the group that has the Claude models.'), make('a', { href: '/keys', textContent: say('去创建', 'Create') })],
      [false, say('接入 Claude Code', 'Connect Claude Code'), say('按文档把密钥填进 Claude Code，发出第一条消息。', 'Put the key into Claude Code as the docs show and send a message.'), docs()],
    ]
    // Nothing here tells whether the client is installed (a key may be made by hand), so its steps are never ticked.
    const next = steps.findIndex(([done]) => !done)
    return make('section', { className: 'fg-guide' },
      make('h2', { textContent: say('三步开始使用', 'Three steps to start') }),
      make('ol', {}, ...steps.map(([done, title, text, action], i) => {
        const item = make('li', { className: done ? 'done' : i === next ? 'next' : '' },
          make('b', { textContent: done ? '✓' : String(i + 1) }),
          make('div', {}, make('h3', { textContent: title + (done ? say('（已完成）', ' (done)') : '') }), make('p', { textContent: text }), ...(done || !action ? [] : [action])))
        if (i === next) item.setAttribute('aria-current', 'step')
        return item
      })),
      ...(client ? [make('p', { className: 'fg-other' }, say('我用终端里的 Claude Code，或者用 Mac / Linux：', 'I use Claude Code in a terminal, or a Mac or Linux: '),
        ...(figures.keys > 0 ? [] : [make('a', { href: '/keys', textContent: say('创建 API 密钥', 'create an API key') }), say('，再', ', then ')]),
        Object.assign(docs(), { textContent: say('看接入文档', 'read the docs') }))] : []))
  }

  function openContact() {
    const copy = make('button', { type: 'button', textContent: zh() ? '复制' : 'Copy' })
    copy.onclick = () => navigator.clipboard.writeText(CONTACT).then(
      () => { copy.textContent = zh() ? '已复制' : 'Copied' },
      () => { copy.textContent = zh() ? '请手动复制' : 'Copy it by hand' })
    const close = make('button', { type: 'button', className: 'btn btn-primary btn-sm', textContent: zh() ? '关闭' : 'Close' })
    const dialog = make('dialog', { className: 'fg-contact' }, make('div', {},
      make('h2', { id: 'fg-contact', textContent: zh() ? '充值请联系开发者' : 'Contact the developer to top up' }),
      make('p', { textContent: zh() ? '加微信，告诉开发者你的登录邮箱和要充多少。' : 'Add this WeChat account and give your sign-in email and the amount.' }),
      make('div', { className: 'fg-id' }, CONTACT, copy), close))
    dialog.setAttribute('aria-labelledby', 'fg-contact')
    close.onclick = () => dialog.close()
    dialog.onclick = (event) => { if (event.target === dialog) dialog.close() }
    dialog.onclose = () => dialog.remove()
    document.body.append(dialog)
    dialog.showModal()
  }

  function join() {
    // The public address answers no administration request (nginx): those pages would only show errors.
    if (PUBLIC && location.pathname.startsWith('/admin')) return void location.replace('/dashboard')
    const language = zh() ? 'zh' : 'en'
    const sign = document.querySelector('.min-h-screen > .max-w-md > .card-glass')?.closest('.min-h-screen')
    let back = document.querySelector('.fg-home')
    if (sign && back?.dataset.state !== language) {
      back?.remove()
      back = make('a', { href: '/', className: 'fg-home', textContent: language === 'zh' ? '← 返回首页' : '← Back to home' })
      back.dataset.state = language
      sign.prepend(back)
    }
    const sidebar = document.querySelector('aside.sidebar')
    if (sidebar) {
      const collapsed = !!sidebar.querySelector('.sidebar-header-collapsed')
      askForClient()
      const state = language + collapsed + !!client
      let site = sidebar.querySelector('.fg-site')
      if (site?.dataset.state !== state) {
        site?.remove()
        site = make('div', { className: 'fg-site' }, ...(client ? [...LINKS, clientLink()] : LINKS).map(([href, chinese, english, path]) => {
          const label = language === 'zh' ? chinese : english
          const link = make('a', { href, className: `sidebar-link${collapsed ? ' sidebar-link-collapsed' : ''}`, title: collapsed ? label : '' }, icon(path))
          if (collapsed) link.setAttribute('aria-label', label)
          else link.append(make('span', { textContent: label }))
          return link
        }))
        site.dataset.state = state
        sidebar.querySelector('.sidebar-header')?.after(site)
      }
      if (PUBLIC) {
        const first = sidebar.querySelector('.sidebar-nav > .sidebar-section')
        if (first?.querySelector('a[href^="/admin/"]')) first.hidden = true
      }
    }
    const main = document.querySelector('header.glass + main')
    const card = document.querySelector('.fg-cache')
    if (location.pathname !== '/dashboard') card?.remove()
    else if (main && figures && card?.dataset.state !== language + figures.at) {
      card?.remove()
      main.prepend(cacheCard(language))
    }
    const first = document.querySelector('.fg-guide')
    const steps = main && location.pathname === '/dashboard' && figures?.requests === 0 && balance !== null && client !== undefined ? `${language}${balance > 0}${figures.keys > 0}${client}` : ''
    if (first && first.dataset.state !== steps) first.remove()
    if (steps && !first?.isConnected) {
      const added = guide(language)
      added.dataset.state = steps
      main.prepend(added)
    } else if (first?.isConnected && main.firstElementChild !== first) main.prepend(first)
    const menu = document.querySelector('header.glass button[aria-label][class*="rounded-xl"]')?.parentElement
    let top = document.querySelector('.fg-topup')
    if (menu && top?.dataset.state !== language) {
      top?.remove()
      top = make('button', { type: 'button', className: 'fg-topup', textContent: language === 'zh' ? '充值' : 'Top up' })
      top.dataset.state = language
      top.onclick = openContact
      menu.before(top)
    }
  }

  // Before the console's own router sees the click.
  document.addEventListener('click', (event) => {
    if (event.button || event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return
    const link = event.target.closest?.('a[href]')
    if (!link) return
    const to = link.closest('.sidebar-header') ? '/' : link.getAttribute('href').startsWith('/model-plaza') ? '/models.html' : ''
    if (!to) return
    event.preventDefault(); event.stopImmediatePropagation()
    location.assign(to)
  }, true)

  let waiting = false
  const watch = () => {
    new MutationObserver(() => {
      if (waiting) return
      waiting = true
      requestAnimationFrame(() => { waiting = false; join() })
    }).observe(document.documentElement, { childList: true, subtree: true, attributes: true, attributeFilter: ['lang', 'class'] })
    join()
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', watch)
  else watch()
})()
