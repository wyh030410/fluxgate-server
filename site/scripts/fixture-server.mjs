// Serves the built site with fixture API responses on 127.0.0.1. Local checks only.
import { createReadStream, existsSync, readFileSync, statSync } from 'node:fs'
import http from 'node:http'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const DIST = fileURLToPath(new URL('../dist/', import.meta.url))
const fixture = (name) => readFileSync(new URL(`../../tools/site-check/fixtures/${name}`, import.meta.url), 'utf8')
const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml', '.png': 'image/png', '.ico': 'image/x-icon' }

// Pages and /site/ files get the shared headers that docs/SITE-DEPLOY.md prescribes, so the checks also cover the CSP.
const note = readFileSync(new URL('../../docs/SITE-DEPLOY.md', import.meta.url), 'utf8').replaceAll('\r\n', '\n')
const SITE_HEADERS = Object.fromEntries(
  [.../# snippets\/fluxgate-site-headers\.conf\n[\s\S]*?```/.exec(note)[0].matchAll(/add_header (\S+) "([^"]+)"/g)].map((match) => [match[1], match[2]]),
)
if (!SITE_HEADERS['Content-Security-Policy']) throw new Error('no CSP in docs/SITE-DEPLOY.md')

export const TOKEN = 'fixture-session-token'
export const user = { id: 7, email: 'fixture@example.com', username: '示例用户', balance: 12.345, avatar_url: 'https://avatar.example/a.png' }
/** `state.plazaStatus` can be changed between page loads. */
export async function startServer() {
  const state = { plazaStatus: 200 }
  const server = http.createServer((request, response) => {
    const url = new URL(request.url, 'http://fixture')
    const json = (status, body) => {
      response.writeHead(status, { 'content-type': 'application/json' })
      response.end(typeof body === 'string' ? body : JSON.stringify(body))
    }
    const pathname = url.pathname

    if (pathname === '/api/v1/settings/public') return json(200, fixture('settings-public.json'))
    if (pathname === '/api/v1/model-plaza') {
      return state.plazaStatus === 200 ? json(200, fixture('model-plaza.json')) : json(state.plazaStatus, { code: state.plazaStatus, message: 'fixture' })
    }
    if (pathname === '/api/v1/auth/me') {
      return request.headers.authorization === `Bearer ${TOKEN}` ? json(200, { code: 0, message: 'success', data: user }) : json(401, { code: 'UNAUTHORIZED', message: 'fixture' })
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
  return { origin: `http://127.0.0.1:${server.address().port}`, state, close: () => server.close() }
}
