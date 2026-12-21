// Deliberately fake, local-only browser fixture for fg-auth.js.  It exists to
// exercise navigation and session-state branches before a real gateway
// contract is available.  It is never copied by the web deployment commands.
//
//   node tools/site-check/fg-auth-fixture-server.mjs
//   http://127.0.0.1:4177/__fixture/valid   -> verified session
//   http://127.0.0.1:4177/__fixture/expired -> rejected refresh
// The optional form case accepts only the literal non-secret test marker
// `fixture-user` and never runs in production code or deployment assets.
import { createReadStream, existsSync } from 'node:fs'
import { createServer } from 'node:http'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../../web')
const port = Number(process.env.FG_AUTH_FIXTURE_PORT || 4177)

function sendJSON(res, status, value) {
  res.writeHead(status, { 'content-type': 'application/json', 'cache-control': 'no-store' })
  res.end(JSON.stringify(value))
}

createServer((req, res) => {
  const url = new URL(req.url || '/', 'http://fixture.invalid')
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
  if (url.pathname === '/api/status') return sendJSON(res, 200, { success: true, data: {} })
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
