// Historical filename retained for imports. Production always uses nginx paths.
if (location.pathname.endsWith('/models.html')) {
  const mount = () => {
    const host = document.querySelector('[data-legacy-plaza]')
    if (!host || host.querySelector('model-plaza')) return
    const el = document.createElement('model-plaza')
    el.setAttribute('api', '/api/pricing')
    el.setAttribute('official', '/plaza/official.json')
    el.setAttribute('no-key', '')
    el.setAttribute('no-perf', '')
    host.replaceChildren(el)
  }
  const observer = new MutationObserver(() => { if (document.querySelector('[data-legacy-plaza]')) { observer.disconnect(); mount() } })
  observer.observe(document.documentElement, { childList: true, subtree: true })
  mount()
}
