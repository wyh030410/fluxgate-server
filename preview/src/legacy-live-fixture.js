if (location.pathname.endsWith('/models.html')) {
  const mount = () => {
    const host = document.querySelector('main.plaza')
    if (!host || host.querySelector('model-plaza')) return
    const fixture = new URLSearchParams(location.search).get('fixture') || 'normal'
    const el = document.createElement('model-plaza')
    el.setAttribute('api', `/mock/pricing?fixture=${fixture}`)
    el.setAttribute('official', '/mock/official')
    el.setAttribute('no-key', '')
    el.setAttribute('no-perf', '')
    host.replaceChildren(el)
  }
  const observer = new MutationObserver(() => { if (document.querySelector('main.plaza')) { observer.disconnect(); mount() } })
  observer.observe(document.documentElement, { childList: true, subtree: true })
  mount()
}
