import assert from 'node:assert/strict'
import test, { beforeEach } from 'node:test'
import { api, ApiError } from '../src/lib/api.ts'
import { loadSession, logout } from '../src/lib/auth.ts'

interface Call { url: string; method: string; headers: Record<string, string>; body: unknown }
let calls: Call[] = []
let store: Map<string, string>

const ok = (data: unknown) => Response.json({ code: 0, message: 'success', data })
const fail = (status: number, message: string) => Response.json({ code: status, message }, { status })

function serve(handler: (call: Call) => Response) {
  globalThis.fetch = async (url, init = {}) => {
    const call: Call = {
      url: String(url),
      method: init.method ?? 'GET',
      headers: init.headers as Record<string, string>,
      body: init.body ? JSON.parse(String(init.body)) : undefined,
    }
    calls.push(call)
    return handler(call)
  }
}

beforeEach(() => {
  calls = []
  store = new Map()
  Object.defineProperty(globalThis, 'localStorage', {
    configurable: true,
    value: {
      getItem: (key: string) => store.get(key) ?? null,
      setItem: (key: string, value: string) => void store.set(key, value),
      removeItem: (key: string) => void store.delete(key),
    },
  })
})

const user = { id: 7, email: 'a@example.com', username: 'a', balance: 1 }
const signIn = () => {
  store.set('auth_token', 'old')
  store.set('refresh_token', 'refresh-1')
}

test('a guest makes no request', async () => {
  serve(() => assert.fail('no request expected'))
  assert.equal(await loadSession(), null)
})

test('a valid token is confirmed with /auth/me', async () => {
  signIn()
  serve(() => ok(user))
  assert.deepEqual(await loadSession(), { user, token: 'old' })
  assert.equal(calls[0]!.url, '/api/v1/auth/me')
  assert.equal(calls[0]!.headers.Authorization, 'Bearer old')
})

test('an expired token is renewed once and the new pair is stored', async () => {
  signIn()
  serve(({ url, headers }) => {
    if (url.endsWith('/auth/refresh')) return ok({ access_token: 'new', refresh_token: 'refresh-2', expires_in: 60 })
    return headers.Authorization === 'Bearer new' ? ok(user) : fail(401, 'expired')
  })
  assert.equal((await loadSession())?.token, 'new')
  assert.equal(store.get('refresh_token'), 'refresh-2')
  assert.equal(calls.filter(({ url }) => url.endsWith('/auth/refresh')).length, 1)
})

test('a rejected refresh is a guest, a server failure is an error', async () => {
  signIn()
  serve(({ url }) => fail(401, url))
  assert.equal(await loadSession(), null)
  serve(() => fail(502, 'bad gateway'))
  await assert.rejects(loadSession(), (error) => error instanceof ApiError && error.status === 502)
})

test('a stalled renewal gives up after 30 seconds and keeps the session', async (t) => {
  signIn()
  const before = [...store]
  const timeout = t.mock.method(AbortSignal, 'timeout', () => AbortSignal.abort(new DOMException('timed out', 'TimeoutError')))
  globalThis.fetch = async (url, init = {}) => {
    if (init.signal?.aborted) throw init.signal.reason
    return fail(401, String(url))
  }
  await assert.rejects(loadSession(), (error) => error instanceof ApiError && error.status === 0)
  assert.deepEqual(timeout.mock.calls.map((call) => call.arguments), [[30_000]])
  assert.deepEqual([...store], before)
})

test('logout clears the session even when the server fails', async () => {
  signIn()
  store.set('theme', 'light')
  serve(() => fail(500, 'down'))
  await logout()
  assert.deepEqual([...store.keys()], ['theme'])
})

test('a body without the envelope is an error', async () => {
  serve(() => new Response('<!doctype html>', { status: 200 }))
  await assert.rejects(api('/settings/public'), ApiError)
})
