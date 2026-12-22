// Serves the built site with fixture API responses on 127.0.0.1. Local checks only.
import { createReadStream, existsSync, readFileSync, statSync } from 'node:fs'
import http from 'node:http'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const DIST = fileURLToPath(new URL('../dist/', import.meta.url))
const fixture = (name) => readFileSync(new URL(`../../tools/site-check/fixtures/${name}`, import.meta.url), 'utf8')
const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml', '.png': 'image/png', '.ico': 'image/x-icon' }

export const TOKEN = 'fixture-session-token'
export const user = { id: 7, email: 'fixture@example.com', username: '示例用户', balance: 12.345 }
const group = { id: 1, name: 'Claude 标准', platform: 'anthropic' }
export const fixtureKey = {
  id: 11, key: 'sk-fixture-not-a-real-key', name: '示例密钥', status: 'active',
  expires_at: null, created_at: '2026-12-01T00:00:00Z', group,
}

/** `state` can be changed between page loads: plazaStatus, keys, groups, headers(path). `requests` records every API call. */
export async function startServer(state = {}) {
  Object.assign(state, { plazaStatus: 200, keys: [fixtureKey], groups: [group], headers: () => ({}), ...state })
  const requests = []
  const server = http.createServer(async (request, response) => {
    const url = new URL(request.url, 'http://fixture')
    const json = (status, body) => {
      response.writeHead(status, { 'content-type': 'application/json' })
      response.end(typeof body === 'string' ? body : JSON.stringify(body))
    }
    const ok = (data) => json(200, { code: 0, message: 'success', data })
    const pathname = url.pathname

    if (pathname.startsWith('/api/') || pathname.startsWith('/v1/')) {
      let body = ''
      for await (const chunk of request) body += chunk
      const authorization = request.headers.authorization
      requests.push({ method: request.method, path: pathname, query: url.search, authorization, body: body && JSON.parse(body) })
      const signedIn = authorization === `Bearer ${TOKEN}`

      if (pathname === '/api/v1/settings/public') return json(200, fixture('settings-public.json'))
      if (pathname === '/api/v1/model-plaza') {
        return state.plazaStatus === 200 ? json(200, fixture('model-plaza.json')) : json(state.plazaStatus, { code: state.plazaStatus, message: 'fixture' })
      }
      if (pathname.startsWith('/v1/')) {
        if (authorization !== `Bearer ${fixtureKey.key}`) return json(401, { error: { message: 'Invalid API key' } })
        if (pathname === '/v1/models') return json(200, { object: 'list', data: [{ id: 'claude-opus-5-5' }, { id: 'claude-sonnet-5-5' }] })
        response.writeHead(200, { 'content-type': 'text/event-stream' })
        for (const text of ['你好！', '这是夹具返回的', '示例回复。']) {
          response.write(`data: ${JSON.stringify({ choices: [{ delta: { content: text }, finish_reason: null }] })}\n\n`)
          await new Promise((resolve) => setTimeout(resolve, 40))
        }
        response.end('data: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n')
        return
      }
      if (!signedIn) return json(401, { code: 401, message: 'Unauthorized' })
      if (pathname === '/api/v1/auth/me') return ok(user)
      if (pathname === '/api/v1/groups/available') return ok(state.groups)
      if (pathname === '/api/v1/keys' && request.method === 'POST') return ok({ ...fixtureKey, id: 12, name: JSON.parse(body).name })
      if (pathname === '/api/v1/keys') return ok({ items: state.keys, total: state.keys.length, page: 1, page_size: 100, pages: 1 })
      return json(404, { code: 404, message: 'not found' })
    }

    const name = pathname === '/' ? 'home.html' : pathname.endsWith('/') ? `${pathname}index.html` : pathname
    const file = path.join(DIST, name)
    if (!file.startsWith(DIST) || !existsSync(file) || !statSync(file).isFile()) {
      response.writeHead(404)
      return response.end()
    }
    response.writeHead(200, { 'content-type': TYPES[path.extname(file)] ?? 'application/octet-stream', ...state.headers(pathname) })
    createReadStream(file).pipe(response)
  })
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve))
  return { origin: `http://127.0.0.1:${server.address().port}`, state, requests, close: () => server.close() }
}
