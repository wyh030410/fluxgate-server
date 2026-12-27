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

/** The parts of the console that public/site/console-7 looks for: nothing of sub2api's own look. */
const CONSOLE = `<!doctype html><html lang="zh" class="dark"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>Console</title><link rel="icon" href="/brand/favicon.ico">
<link rel="stylesheet" href="/fixture-console.css"><link rel="stylesheet" href="/site/console-7/colors.css"><link rel="stylesheet" href="/site/console-7/style.css"><script src="/site/console-7/console.js"></script><script defer src="/fixture-console.js"></script></head>
<body><aside class="sidebar"><div class="sidebar-header">Fluxgate</div><nav class="sidebar-nav"></nav></aside><div><header class="glass"></header><main></main></div></body></html>`
const CONSOLE_STYLE = '*{box-sizing:border-box}body,h1,h2,h3,p{margin:0}body{display:flex;font-family:system-ui}.sidebar{width:230px;min-height:100vh}.sidebar-link{display:flex;gap:12px;align-items:center;padding:8px;text-decoration:none}main{padding:24px}body>div{flex:1;min-width:0}@media(max-width:600px){body{display:block}.sidebar{width:auto;min-height:0}}.min-h-screen{position:relative;display:flex;align-items:center;justify-content:center;min-height:100vh;padding:16px}.max-w-md{width:100%;max-width:448px}.mb-8{margin-bottom:100px;text-align:center}.card-glass{display:grid;gap:18px;padding:32px}'
/** A sign-in page of the console: the parts of AuthLayout.vue and its forms that console.js looks for. */
const signPage = ({ google, forgot }) => CONSOLE.replace(/<body>[\s\S]*<\/body>/, `<body><div class="min-h-screen"><div class="max-w-md"><div class="mb-8"><h1>Fluxgate</h1></div>
<div class="card-glass"><h2>Form</h2><input class="input" type="email">${forgot ? '<a href="/forgot-password">Forgot</a>' : ''}<button class="btn btn-primary">OK</button>${google ? '<button class="btn btn-secondary"><span>Google</span></button>' : ''}</div>
<div class="mt-6"><a href="/register">Other</a></div></div></div></body>`)
const CONSOLE_SCRIPT = `for (const url of ['/fixture/auth/me', '/fixture/usage/dashboard/stats']) { const request = new XMLHttpRequest(); request.open('GET', url); request.send() }`

/** `state` can be changed between page loads; `requests` lists the calls made with a login token or a key. */
export async function startServer() {
  const state = { plazaStatus: 200, plaza: fixture('model-plaza.json'), keys, failure: null, client: null, console: { balance: 0, keys: 0 }, sign: {}, user }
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

    if (pathname === '/fixture-console.css') {
      response.writeHead(200, { 'content-type': TYPES['.css'] })
      return response.end(CONSOLE_STYLE)
    }
    if (pathname === '/dashboard' || pathname === '/fixture-console.js') {
      response.writeHead(200, { 'content-type': pathname === '/dashboard' ? TYPES['.html'] : TYPES['.js'] })
      return response.end(pathname === '/dashboard' ? CONSOLE : CONSOLE_SCRIPT)
    }
    if (['/login', '/register', '/email-verify'].includes(pathname)) {
      response.writeHead(200, { 'content-type': TYPES['.html'] })
      return response.end(signPage(state.sign))
    }
    if (/^\/client\/.*\.exe$/.test(pathname) && state.client) {
      response.writeHead(200, { 'content-type': 'application/octet-stream' })
      return response.end('fixture')
    }
    if (pathname === '/fixture/auth/me') return json(200, { code: 0, data: { balance: state.console.balance, email: state.user.email } })
    if (pathname === '/fixture/usage/dashboard/stats') {
      const { requests = 0, keys } = state.console
      return json(200, { code: 0, data: { total_requests: requests, total_api_keys: keys, total_input_tokens: requests * 100, total_cache_read_tokens: requests * 900 } })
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
      if (pathname === '/api/v1/auth/me') return ok(state.user)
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
