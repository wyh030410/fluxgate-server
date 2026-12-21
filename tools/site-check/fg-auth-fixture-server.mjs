// Deliberately fake, local-only browser fixture for fg-auth.js.  It exists to
// exercise navigation and session-state branches before a real gateway
// contract is available.  It is never copied by the web deployment commands.
//
//   node tools/site-check/fg-auth-fixture-server.mjs
//   http://127.0.0.1:4177/__fixture/valid   -> verified session
//   http://127.0.0.1:4177/__fixture/expired -> rejected refresh
//   http://127.0.0.1:4177/__fixture/contract/<normal|pricing-pending|status-pending|both-pending|sequence|status-focus>
//     -> local-only public pricing/status contract fixture; inspect request counts at /__fixture/requests
// The optional form case accepts only the literal non-secret test marker
// `fixture-user` and never runs in production code or deployment assets.
import { createReadStream, existsSync } from 'node:fs'
import { createServer } from 'node:http'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../web')
const port = Number(process.env.FG_AUTH_FIXTURE_PORT || 4177)
const requests = { pricing: 0, status: 0 }

function sendJSON(res, status, value) {
  res.writeHead(status, { 'content-type': 'application/json', 'cache-control': 'no-store' })
  res.end(JSON.stringify(value))
}

createServer((req, res) => {
  const url = new URL(req.url || '/', 'http://fixture.invalid')
  const contract = /(?:^|;\s*)fg_contract=([^;]+)/.exec(req.headers.cookie || '')?.[1] || 'normal'
  if (url.pathname.startsWith('/__fixture/contract/')) {
    const scenario = url.pathname.split('/').pop()
    if (!['normal', 'pricing-pending', 'status-pending', 'both-pending', 'sequence', 'status-focus'].includes(scenario)) {
      res.writeHead(404); res.end('unknown fixture scenario'); return
    }
    requests.pricing = 0; requests.status = 0
    res.writeHead(302, { location: '/models.html', 'set-cookie': `fg_contract=${scenario}; Path=/; SameSite=Lax` })
    res.end()
    return
  }
  if (url.pathname === '/__fixture/requests') return sendJSON(res, 200, { ...requests, contract })
  if (url.pathname === '/api/pricing') {
    requests.pricing++
    if (contract === 'pricing-pending' || contract === 'both-pending' || (contract === 'sequence' && requests.pricing <= 2)) {
      res.writeHead(503, { 'content-type': 'application/json', 'cache-control': 'no-store', 'retry-after': '3' })
      res.end(JSON.stringify({ error: 'pending_contract', retry: true }))
      return
    }
    return sendJSON(res, 200, { data: [{ model_name: 'fixture-model', vendor_id: 1, model_ratio: 1, completion_ratio: 1, enable_groups: ['default'], supported_endpoint_types: ['openai'] }], vendors: [{ id: 1, name: 'Fixture' }], group_ratio: { default: 1 }, usable_group: { default: 'Fixture' } })
  }
  if (url.pathname === '/api/status') {
    requests.status++
    if (contract === 'status-pending' || contract === 'both-pending' || (contract === 'sequence' && requests.status <= 2) || (contract === 'status-focus' && requests.status <= 2)) {
      res.writeHead(503, { 'content-type': 'application/json', 'cache-control': 'no-store', 'retry-after': contract === 'status-focus' ? '20' : '3' })
      res.end(JSON.stringify({ error: 'pending_contract', retry: true }))
      return
    }
    return sendJSON(res, 200, { success: true, data: {} })
  }
  if (url.pathname === '/__fixture/valid' || url.pathname === '/__fixture/expired') {
    const value = url.pathname.endsWith('/valid') ? 'valid' : 'expired'
    res.writeHead(302, { location: '/', 'set-cookie': `new_api_has_session=${value}; Path=/; SameSite=Lax` })
    res.end()
    return
  }
  if (url.pathname === '/api/user/auth/refresh') {
    if ((req.headers.cookie || '').includes('new_api_has_session=valid')) {
      sendJSON(res, 200, { success: true, data: { user: { id: 'fixture-user', username: 'Fixture User' }, session: { sid: 'fixture-session' } } })
      return
    }
    sendJSON(res, 401, { success: false, message: 'fixture session rejected' })
    return
  }
  if (url.pathname === '/api/user/auth/logout') return sendJSON(res, 200, { success: true })
  if (url.pathname === '/api/user/login') {
    let body = ''
    req.setEncoding('utf8')
    req.on('data', (chunk) => { body += chunk })
    req.on('end', () => {
      let username = ''
      try { username = JSON.parse(body).username } catch {}
      if (username !== 'fixture-user') {
        sendJSON(res, 401, { success: false, message: 'fixture rejected non-fixture input' })
        return
      }
      res.setHeader('set-cookie', 'new_api_has_session=valid; Path=/; SameSite=Lax')
      sendJSON(res, 200, { success: true, data: { user: { id: 'fixture-user', username: 'Fixture User' }, session: { sid: 'fixture-session' } } })
    })
    return
  }
  const relative = url.pathname === '/' ? 'home.html' : url.pathname.replace(/^\/+/, '')
  const file = path.resolve(root, relative)
  if (!file.startsWith(root + path.sep) || !existsSync(file)) {
    res.writeHead(404)
    res.end('not found')
    return
  }
  createReadStream(file).pipe(res)
}).listen(port, '127.0.0.1', () => {
  console.log(`FG_AUTH_FIXTURE_PORT=${port} http://127.0.0.1:${port}/__fixture/valid`)
})
