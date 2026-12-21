const timeoutMs = 1000
let shared

export function pricingRequest() {
  if (shared) return shared
  const controller = new AbortController()
  const timer = window.setTimeout(() => controller.abort(), timeoutMs)
  shared = fetch('/api/pricing', { signal: controller.signal })
    .then(async response => {
      if (!response.ok) throw new Error(`HTTP ${response.status}`)
      const body = await response.json()
      if (!body || !Array.isArray(body.data)) throw new Error('空响应')
      return body
    })
    .catch(error => { if (error.name === 'AbortError') throw new Error('请求超时'); throw error })
    .finally(() => window.clearTimeout(timer))
  return shared
}

window.__fluxgatePricing = pricingRequest
