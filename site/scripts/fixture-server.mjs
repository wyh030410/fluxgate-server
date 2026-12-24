// Serves the built site with fixture API responses on 127.0.0.1. Local checks only.
import { createReadStream, existsSync, readFileSync, statSync } from 'node:fs'
import http from 'node:http'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { CLIENT } from '../test/client-fixtures.ts'

const DIST = fileURLToPath(new URL('../dist/', import.meta.url))
const fixture = (name) => readFileSync(new URL(`../../tools/site-check/fixtures/${name}`, import.meta.url), 'utf8')
const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml', '.png': 'image/png', '.woff2': 'font/woff2', '.ico': 'image/x-icon' }

// Pages and /site/ files get the shared headers that docs/SITE-DEPLOY.md prescribes, so the checks also cover the CSP.
const note = readFileSync(new URL('../../docs/SITE-DEPLOY.md', import.meta.url), 'utf8').replaceAll('\r\n', '\n')
const SITE_HEADERS = Object.fromEntries(
  [.../# snippets\/fluxgate-site-headers\.conf\n[\s\S]*?```/.exec(note)[0].matchAll(/add_header (\S+) "([^"]+)"/g)].map((match) => [match[1], match[2]]),
)
if (!SITE_HEADERS['Content-Security-Policy']) throw new Error('no CSP in docs/SITE-DEPLOY.md')

export const TOKEN = 'fixture-session-token'
export const user = { id: 7, email: 'fixture@example.com', username: '示例用户', balance: 12.345, avatar_url: 'https://avatar.example/a.png' }
/** What the fixture model answers: markup that must appear as typed. */
export const REPLY = '你好！<img src=x onerror="document.title=1"> **不是粗体** [链接](https://other.example/)'
const group = { id: 1, name: 'Claude 标准', platform: 'anthropic' }
const key = (id, name) => ({ id, key: `sk-fixture-${id}-${'x'.repeat(20)}`, name, status: 'active', expires_at: null, group })
export const keys = [key(11, '示例密钥'), key(12, '另一个密钥')]

const PING = 'data: {"type": "ping"}\n\n'
/** How a reply can fail with HTTP 200. The errors are what sub2api writes: see test/client.test.ts. */
const FAILURES = {
  cut: (text) => text,
  noBalance: () => `${PING}{"error":{"message":"insufficient balance","type":"billing_error"}}`,
  errorFirst: () => `${PING}data: {"type":"error","error":{"type":"rate_limit_error","message":"Concurrency limit exceeded for <b>user</b>"}}\n\n`,
  errorAfterText: (text) => `${text}data: {"error":{"message":"upstream stream disconnected","type":"stream_read_error"}}\n\n`,
}

/** The models on sale at launch, at the given group multiplier. */
export function launchPlaza(rate) {
  const plaza = JSON.parse(fixture('model-plaza-launch.json'))
  for (const group of plaza.data.groups) group.rate_multiplier = rate
  return plaza
}

/** `state` can be changed between page loads; `requests` lists the calls made with a login token or a key. */
export async function startServer() {
  const state = { plazaStatus: 200, plaza: fixture('model-plaza.json'), keys, failure: null, client: null }
  const requests = []
  /** Requests that followed the redirect to another origin. */
  const redirected = []
  const server = http.createServer((request, response) => {
    const url = new URL(request.url, 'http://fixture')
    const json = (status, body) => {
      response.writeHead(status, { 'content-type': 'application/json' })
      response.end(typeof body === 'string' ? body : JSON.stringify(body))
    }
    const pathname = url.pathname

    // state.client: null (nothing published), or an answer such as those in BAD_CLIENTS.
    if (pathname === '/client/latest.json' && state.client) {
      const { status = 200, type = 'application/json', body, redirect } = state.client
      if (redirect) {
        response.writeHead(302, { location: `http://localhost:${server.address().port}/other-origin.json` })
        return response.end()
      }
      response.writeHead(status, { 'content-type': type, 'cache-control': 'no-cache', 'x-content-type-options': 'nosniff', 'content-security-policy': "default-src 'none'; sandbox" })
      return response.end(body)
    }
    if (pathname === '/other-origin.json') {
      redirected.push(request.headers.host)
      response.writeHead(200, { 'content-type': 'application/json', 'access-control-allow-origin': '*' })
      return response.end(JSON.stringify(CLIENT))
    }

    if (pathname === '/api/v1/settings/public') return json(200, fixture('settings-public.json'))
    if (pathname === '/api/v1/model-plaza') {
      return state.plazaStatus === 200 ? json(200, state.plaza) : json(state.plazaStatus, { code: state.plazaStatus, message: 'fixture' })
    }
    const { authorization } = request.headers
    if (pathname.startsWith('/api/v1/')) {
      requests.push(pathname)
      const ok = (data) => json(200, { code: 0, message: 'success', data })
      if (authorization !== `Bearer ${TOKEN}`) return json(401, { code: 'UNAUTHORIZED', message: 'fixture' })
      if (pathname === '/api/v1/auth/me') return ok(user)
      if (pathname === '/api/v1/keys') return ok({ items: state.keys, total: state.keys.length, page: 1, page_size: 100, pages: 1 })
      const found = keys.find(({ id }) => pathname === `/api/v1/keys/${id}`)
      return found ? ok(found) : json(404, { code: 404, message: 'API key not found' })
    }
    if (pathname.startsWith('/v1/')) {
      requests.push(pathname)
      if (!keys.some((entry) => authorization === `Bearer ${entry.key}`)) return json(401, { code: 'INVALID_API_KEY', message: 'Invalid API key' })
      if (pathname === '/v1/models') return json(200, { object: 'list', data: [{ id: 'claude-opus-5-5' }, { id: 'claude-sonnet-5-5' }] })
      response.writeHead(200, { 'content-type': 'text/event-stream' })
      const parts = [...REPLY.match(/[\s\S]{1,12}/g).map((content) => ({ delta: { content }, finish_reason: null })), { delta: {}, finish_reason: 'stop' }]
      if (state.failure === 'reset') {
        response.write(`data: ${JSON.stringify({ choices: [parts[0]] })}\n\n`)
        return setTimeout(() => response.destroy(), 200)
      }
      if (state.failure) return response.end(FAILURES[state.failure](`data: ${JSON.stringify({ choices: [parts[0]] })}\n\n`))
      response.end(`${parts.map((part) => `data: ${JSON.stringify({ choices: [part] })}\n\n`).join('')}data: [DONE]\n\n`)
      return
    }

    const name = pathname === '/' ? 'home.html' : pathname
    const file = path.join(DIST, name)
    if (!file.startsWith(DIST) || !existsSync(file) || !statSync(file).isFile()) {
      response.writeHead(404)
      return response.end()
    }
    response.writeHead(200, { 'content-type': TYPES[path.extname(file)] ?? 'application/octet-stream', ...((file.endsWith('.html') || pathname.startsWith('/site/')) && SITE_HEADERS) })
    createReadStream(file).pipe(response)
  })
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve))
  return { origin: `http://127.0.0.1:${server.address().port}`, state, requests, redirected, close: () => server.close() }
}
