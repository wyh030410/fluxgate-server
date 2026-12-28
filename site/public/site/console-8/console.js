// Joins the console (sub2api, not changed) to the public site: always dark, ways back to the site, how to top up,
// first steps for a new customer, a hint below the sign-in forms, the share of the input that came from the cache, and
// Chinese for what the console says in English only. nginx adds this file to the
// console's pages. It sends nothing: the figures are read from answers the console has just asked for itself, and the
// one file it reads says which Windows client is published.
(() => {
  const CONTACT = 'wyh17808353591'
  /** The number of site/src/lib/price.ts. */
  const CNY_PER_USD = 7
  const PUBLIC = location.hostname === 'fluxgate.tech'
  // Chinese like the site, whatever the language of the phone or browser, until the visitor chooses one in the header.
  // This runs before the console's own scripts read it (src/i18n/index.ts of sub2api).
  try { localStorage.setItem('theme', 'dark'); localStorage.sub2api_locale ??= 'zh' } catch { /* storage is blocked */ }
  // sub2api's tour of its administration opens by itself for an administrator. Its mark says that it has been seen;
  // style.css hides the entry that starts it again.
  const stored = Storage.prototype.getItem
  Storage.prototype.getItem = function (name) { return /^(admin|user)_guide_/.test(name) ? 'true' : stored.call(this, name) }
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
  /** Administration has an address of its own, with a sign-in of its own. sub2api shows its entries to administrators only. */
  const ADMIN = ['https://sub2api.fluxgate.tech/admin/users', '管理后台', 'Administration', 'M12 3l8 3v6c0 5-3.5 8-8 9-4.5-1-8-4-8-9V6zM9 12l2 2 4-4']
  // The home page is in Chinese only; the docs have the same section in English.
  const clientLink = () => [zh() ? '/#client' : '/docs.html#en-client', '下载客户端', 'Get the client', 'M12 3v11M7 10l5 5 5-5M4 20h16']

  // ---- What sub2api says in English in both languages: answers of its server, and texts written into its pages.
  const CHINESE = {
    'invalid email or password': '邮箱或密码不对。',
    'user is not active': '账号已被停用，请联系客服。',
    'email already exists': '这个邮箱已经注册过了，请直接登录。',
    'email is reserved': '这个邮箱不能注册，请换一个。',
    'invalid email': '邮箱格式不对。',
    'email suffix is not allowed': '这种邮箱不能注册，请换一个常用邮箱。',
    'registration is currently disabled': '现在暂停注册。',
    'email verification is required': '请先验证邮箱。',
    'service temporarily unavailable': '服务暂时不可用，请稍后再试。',
    'invalid or expired verification code': '验证码不对，或者已经过期。',
    'please wait before requesting a new code': '发送太频繁，请过一会儿再发验证码。',
    'too many failed attempts, please request a new code': '输错太多次了，请重新发送验证码。',
    'too many failed attempts, please try again later': '试的次数太多了，请稍后再试。',
    'Too many requests, please try again later': '操作太频繁，请等一分钟再试。',
    'Too many requests, please slow down and try again later': '操作太频繁，请等一分钟再试。',
    'invalid or expired password reset token': '重置密码的链接已经失效，请重新申请。',
    'current password is incorrect': '当前密码不对。',
    'avatar image must be 100KB or smaller': '头像图片不能超过 100KB。',
    'avatar content must be an image': '头像必须是图片。',
    'promo code not found': '没有这个优惠码。',
    'promo code has expired': '优惠码已过期。',
    'promo code is disabled': '优惠码已停用。',
    'promo code has reached maximum uses': '优惠码已经被用完了。',
    'you have already used this promo code': '你已经用过这个优惠码了。',
    'invalid promo code': '优惠码不对。',
    'api key not found': '没有找到这把密钥，可能已经删除了。',
    'Network error. Please check your connection.': '网络连接失败，请检查网络后重试。',
    'Session expired. Please log in again.': '登录已过期，请重新登录。',
    "The page you are looking for doesn't exist or has been moved.": '这个页面不存在，或者已经换了地址。',
    'Go Back': '返回上一页',
    'Go to Dashboard': '去控制台',
  }
  const TITLES = { '404 Not Found': '页面未找到', 'Verify Email': '验证邮箱', 'Reset Password': '重置密码', 'Key Usage': '密钥用量', 'Legal Document': '条款' }
  const CHART = { Input: '输入', Output: '输出', 'Cache Creation': '写入缓存', 'Cache Read': '读取缓存', 'Cache Hit Rate': '缓存命中率' }
  const inChinese = (text) => {
    const said = text.trim()
    if (Object.prototype.hasOwnProperty.call(CHINESE, said)) return CHINESE[said]
    // Answers of nginx have no text of their own.
    const status = /^Request failed with status code (429|5\d\d)$/.exec(said)?.[1]
    return status && (status === '429' ? '操作太频繁，请等一分钟再试。' : '服务器暂时没有响应，请稍后再试。')
  }
  function translate(node) {
    if (node.nodeType === Node.TEXT_NODE) {
      const text = inChinese(node.data)
      if (text) node.data = text
    } else if (node.nodeType === Node.ELEMENT_NODE) {
      const texts = document.createTreeWalker(node, NodeFilter.SHOW_TEXT)
      while (texts.nextNode()) translate(texts.currentNode)
    }
  }
  // The charts are pictures: their words are changed as they are drawn.
  const onChart = (text) => (typeof text !== 'string' || !zh() ? text : text
    .replace(/^(Input|Output|Cache Creation|Cache Read|Cache Hit Rate)(?=: |$)/, (label) => CHART[label])
    .replace(/^Actual: (\S+) \| Standard: (\S+)$/, '实际：$1 | 标准：$2'))
  for (const name of ['fillText', 'measureText']) {
    const draw = CanvasRenderingContext2D.prototype[name]
    CanvasRenderingContext2D.prototype[name] = function (text, ...rest) { return draw.call(this, onChart(text), ...rest) }
  }

  // ---- The Windows client is named only while one is published. The rules are those of site/src/lib/client.ts.
  function isRelease(manifest) {
    const { version, file, sha256, size, date } = manifest ?? {}
    if (![version, file, sha256, date].every((value) => typeof value === 'string')) return false
    const day = /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/.test(date) ? new Date(`${date}T00:00:00Z`) : new Date(NaN)
    return /^[0-9]{1,4}(\.[0-9]{1,4}){2}$/.test(version) && /^Fluxgate-Setup-([0-9.]+)-x64\.exe$/.exec(file)?.[1] === version &&
      /^[0-9a-f]{64}$/.test(sha256) && Number.isSafeInteger(size) && size > 0 && size <= 4 * 1024 ** 3 &&
      !Number.isNaN(day.getTime()) && day.toISOString().startsWith(date)
  }
  // Phones and tablets cannot run the installer: the rule of isHandheld() in the same file.
  const HANDHELD = /Mobi|Android|OpenHarmony/i.test(navigator.userAgent) || (/Macintosh/.test(navigator.userAgent) && navigator.maxTouchPoints > 1)
  /** The checked file name, `false` when there is no client, `undefined` until the answer is there. */
  let client
  let downloading = false
  let asked = false
  async function askForClient() {
    if (asked) return
    asked = true
    let found = false
    try {
      const answer = await fetch('/client/latest.json', { cache: 'no-store', credentials: 'omit', redirect: 'error', signal: AbortSignal.timeout(5000) })
      const type = answer.headers.get('content-type')?.split(';')[0].trim().toLowerCase()
      const text = answer.ok && type === 'application/json' ? await answer.text() : ''
      const manifest = text !== '' && text.length <= 4096 && JSON.parse(text)
      if (isRelease(manifest)) found = manifest.file
    } catch { /* no client is offered */ }
    client = found
    join()
  }

  // ---- Cache hit rate, by the formula of the console's own chart: cache reads / all input.
  let figures = null
  let balance = null
  let email = ''
  const open = XMLHttpRequest.prototype.open
  XMLHttpRequest.prototype.open = function (method, url, ...rest) {
    // Another account may follow without a new page: nothing of the last one may stay, least of all its address.
    if (/\/auth\/(login|logout|register)(\/|\?|$)/.test(url)) { figures = balance = null; email = '' }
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
        email = typeof answer.data.email === 'string' ? answer.data.email : ''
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
  function copyButton(value, label, onFailed, failed = zh() ? '请手动复制' : 'Copy it by hand') {
    const button = make('button', { type: 'button', textContent: label })
    button.onclick = async () => {
      let copied = true
      // Some browsers inside apps have no clipboard at all.
      try { await navigator.clipboard.writeText(value) } catch { copied = false; onFailed?.() }
      button.textContent = !copied ? failed : zh() ? '已复制' : 'Copied'
      setTimeout(() => { button.textContent = label }, copied ? 1600 : 5000)
    }
    return button
  }

  function getClient(say) {
    if (HANDHELD) return [copyButton('https://fluxgate.tech', say('复制网址，到电脑上打开', 'Copy the address for your computer'), undefined, say('在电脑上打开 fluxgate.tech', 'Open fluxgate.tech there'))]
    const download = make('a', { href: `/client/${client}`, textContent: say('下载', 'Download') })
    // After the click, so that it still starts the file.
    download.onclick = () => setTimeout(() => {
      downloading = true
      join()
      document.querySelector('.fg-guide a[href^="/client/"]')?.focus()
    })
    return downloading ? [download, make('a', { href: clientLink()[0], textContent: say('看图', 'See pictures') })] : [download]
  }

  function guide(language) {
    const say = (chinese, english) => (language === 'zh' ? chinese : english)
    const topUp = make('button', { type: 'button', textContent: say('联系充值', 'Top up') })
    topUp.onclick = openContact
    const pay = [balance > 0, say('充值余额', 'Add balance'), say('加开发者微信，把准备好的话发过去。', 'Add the developer on WeChat and send the ready message.'), topUp]
    const docs = () => make('a', { href: say('/docs.html#claude', '/docs.html#en-claude'), textContent: say('看接入文档', 'Read the docs') })
    const steps = client ? [
      pay,
      [false, say('下载 Windows 客户端', 'Get the Windows client'), downloading
        ? say('已开始下载。Windows 拦住时，点「更多信息」→「仍要运行」。', 'The download has started. If Windows stops it: More info → Run anyway.')
        : (balance > 0 ? '' : say('等充值的时候就可以先下载。', 'You can download it while you wait for the top-up. ')) + say('要装在 Windows 10 或 11 的电脑上。', 'It runs on Windows 10 or 11.'), ...getClient(say)],
      [false, say('登录并开始对话', 'Sign in and chat'), say('打开客户端，点「登录 / 注册」，在网页上点「允许」，就能对话。', 'Open the client, click “Log in or sign up”, click “Allow” on the web page, and chat.')],
    ] : [
      pay,
      [figures.keys > 0, say('创建 API 密钥', 'Create an API key'), say('点「创建密钥」，分组选 Claude 模型所在的分组。', 'Create a key in the group that has the Claude models.'), make('a', { href: '/keys', textContent: say('去创建', 'Create') })],
      [false, say('接入 Claude Code', 'Connect Claude Code'), say('按文档把密钥填进 Claude Code，发出第一条消息。', 'Put the key into Claude Code as the docs show and send a message.'), docs()],
    ]
    // Nothing here tells whether the client is installed (a key may be made by hand), so its steps are never ticked.
    const next = steps.findIndex(([done]) => !done)
    return make('section', { className: 'fg-guide' },
      make('h2', { textContent: say('三步开始使用', 'Three steps to start') }),
      make('ol', {}, ...steps.map(([done, title, text, ...actions], i) => {
        const item = make('li', { className: done ? 'done' : i === next ? 'next' : '' },
          make('b', { textContent: done ? '✓' : String(i + 1) }),
          make('div', {}, make('h3', { textContent: title + (done ? say('（已完成）', ' (done)') : '') }), make('p', { textContent: text }), ...(done ? [] : actions)))
        if (i === next) item.setAttribute('aria-current', 'step')
        return item
      })),
      ...(client ? [make('p', { className: 'fg-other' }, say('我用终端里的 Claude Code，或者用 Mac / Linux：', 'I use Claude Code in a terminal, or a Mac or Linux: '),
        ...(figures.keys > 0 ? [] : [make('a', { href: '/keys', textContent: say('创建 API 密钥', 'create an API key') }), say('，再', ', then ')]),
        Object.assign(docs(), { textContent: say('看接入文档', 'read the docs') }))] : []))
  }

  function openContact() {
    const say = (chinese, english) => (zh() ? chinese : english)
    const row = (title, value, label) => {
      const text = make('span', { textContent: value })
      return make('li', {}, make('b', { textContent: title }), make('div', { className: 'fg-id' }, text, copyButton(value, label, () => getSelection().selectAllChildren(text))))
    }
    const close = make('button', { type: 'button', className: 'btn btn-primary btn-sm', textContent: say('关闭', 'Close') })
    const dialog = make('dialog', { className: 'fg-contact' }, make('div', {},
      make('h2', { id: 'fg-contact', textContent: say('充值：加开发者微信', 'Top up: add the developer on WeChat') }),
      make('ol', {},
        row(say('1. 加微信', '1. Add on WeChat'), CONTACT, say('复制微信号', 'Copy the WeChat ID')),
        // Chinese in both languages: the developer reads it.
        row(say('2. 把这句话发过去', '2. Send this message'), `你好，我要给 Fluxgate 充值。登录邮箱：${email || '____'}，金额：____ 元。`, say('复制这句话', 'Copy the message'))),
      make('p', { textContent: say(`${10 * CNY_PER_USD} 元 = 10 美元余额。`, `${10 * CNY_PER_USD} yuan = 10 US dollars of balance.`) }), close))
    dialog.setAttribute('aria-labelledby', 'fg-contact')
    close.onclick = () => dialog.close()
    dialog.onclick = (event) => { if (event.target === dialog) dialog.close() }
    dialog.onclose = () => dialog.remove()
    document.body.append(dialog)
    dialog.showModal()
  }

  // ---- What a sign-in page does not say itself, below its form.
  function signHint(card, language) {
    const say = (chinese, english) => (language === 'zh' ? chinese : english)
    const google = [...card.querySelectorAll('button')].some((button) => button.textContent.includes('Google'))
    const texts = {
      // Without the field, registration is closed.
      '/register': card.querySelector('input[type="email"]') && say('下一步会往邮箱发一个 6 位验证码。', 'Next, a 6-digit code is sent to your email.') + (google ? say('Google 登录要能访问 Google。', ' Google sign-in needs access to Google.') : ''),
      '/email-verify': say(`没收到？先看看垃圾邮件，还没有就加微信 ${CONTACT}。`, `No mail? Look in the spam folder first, or write to WeChat ${CONTACT}.`),
      '/login': !card.querySelector('a[href^="/forgot-password"]') && say(`忘记密码？加微信 ${CONTACT}。`, `Forgot your password? Write to WeChat ${CONTACT}.`),
    }
    const text = texts[location.pathname] || ''
    const shown = card.parentElement.querySelector('.fg-hint')
    if ((shown?.textContent ?? '') === text) return
    shown?.remove()
    if (text) card.after(make('p', { className: 'fg-hint', textContent: text }))
  }

  function join() {
    // The public address answers no administration request (nginx): those pages would only show errors.
    if (PUBLIC && location.pathname.startsWith('/admin')) return void location.replace('/dashboard')
    // sub2api's own home page, with its slogan and links. Its other pages lead there.
    if (location.pathname === '/home') return void location.replace('/')
    const language = zh() ? 'zh' : 'en'
    if (language === 'zh') {
      const title = document.title.replace(/^[^-]+(?= - )/, (name) => TITLES[name] ?? name).replace(/ - AI API Gateway$/, '')
      if (title !== document.title) document.title = title
    }
    const sign = document.querySelector('.min-h-screen > .max-w-md > .card-glass')?.closest('.min-h-screen')
    let back = document.querySelector('.fg-home')
    if (sign && back?.dataset.state !== language) {
      back?.remove()
      back = make('a', { href: '/', className: 'fg-home', textContent: language === 'zh' ? '← 返回首页' : '← Back to home' })
      back.dataset.state = language
      sign.prepend(back)
    }
    if (sign) signHint(sign.querySelector('.card-glass'), language)
    const sidebar = document.querySelector('aside.sidebar')
    if (sidebar) {
      const collapsed = !!sidebar.querySelector('.sidebar-header-collapsed')
      askForClient()
      const section = PUBLIC && sidebar.querySelector('.sidebar-nav > .sidebar-section')
      const admin = !!section && !!section.querySelector('a[href^="/admin/"]')
      if (admin) section.hidden = true
      const state = language + collapsed + !!client + admin
      let site = sidebar.querySelector('.fg-site')
      if (site?.dataset.state !== state) {
        site?.remove()
        site = make('div', { className: 'fg-site' }, ...[...(admin ? [ADMIN] : []), ...LINKS, ...(client ? [clientLink()] : [])].map(([href, chinese, english, path]) => {
          const label = language === 'zh' ? chinese : english
          const link = make('a', { href, className: `sidebar-link${collapsed ? ' sidebar-link-collapsed' : ''}`, title: collapsed ? label : '' }, icon(path))
          if (collapsed) link.setAttribute('aria-label', label)
          else link.append(make('span', { textContent: label }))
          return link
        }))
        site.dataset.state = state
        sidebar.querySelector('.sidebar-header')?.after(site)
      }
    }
    const main = document.querySelector('header.glass + main')
    const card = document.querySelector('.fg-cache')
    // Without a request it would only be empty.
    if (location.pathname !== '/dashboard' || !figures?.requests) card?.remove()
    else if (main && card?.dataset.state !== language + figures.at) {
      card?.remove()
      main.prepend(cacheCard(language))
    }
    const first = document.querySelector('.fg-guide')
    const steps = main && location.pathname === '/dashboard' && figures?.requests === 0 && balance !== null && client !== undefined ? `${language}${balance > 0}${figures.keys > 0}${client}${downloading}` : ''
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
    new MutationObserver((changes) => {
      if (zh()) for (const { type, target, addedNodes } of changes) (type === 'characterData' ? [target] : addedNodes).forEach(translate)
      if (waiting) return
      waiting = true
      requestAnimationFrame(() => { waiting = false; join() })
    }).observe(document.documentElement, { childList: true, subtree: true, characterData: true, attributes: true, attributeFilter: ['lang', 'class'] })
    join()
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', watch)
  else watch()
})()
