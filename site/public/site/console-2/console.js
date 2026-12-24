// Joins the console (sub2api, not changed) to the public site: always dark, ways back to the site, how to top up.
// nginx adds this file to the console's pages. It reads no account data and sends nothing.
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
    const language = zh() ? 'zh' : 'en'
    const sidebar = document.querySelector('aside.sidebar')
    if (sidebar) {
      const collapsed = !!sidebar.querySelector('.sidebar-header-collapsed')
      const state = language + collapsed
      let site = sidebar.querySelector('.fg-site')
      if (site?.dataset.state !== state) {
        site?.remove()
        site = make('div', { className: 'fg-site' }, ...LINKS.map(([href, chinese, english, path]) => {
          const label = language === 'zh' ? chinese : english
          const link = make('a', { href, className: `sidebar-link${collapsed ? ' sidebar-link-collapsed' : ''}`, title: collapsed ? label : '' }, icon(path))
          if (collapsed) link.setAttribute('aria-label', label)
          else link.append(make('span', { textContent: label }))
          return link
        }))
        site.dataset.state = state
        sidebar.querySelector('.sidebar-header')?.after(site)
      }
      // The public address answers no administration request (nginx), so its menu leads nowhere there.
      if (PUBLIC) {
        const first = sidebar.querySelector('.sidebar-nav > .sidebar-section')
        if (first?.querySelector('a[href^="/admin/"]')) first.hidden = true
      }
    }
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
