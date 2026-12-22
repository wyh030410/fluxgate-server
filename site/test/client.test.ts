import assert from 'node:assert/strict'
import test, { beforeEach } from 'node:test'
import { api, ApiError } from '../src/lib/api.ts'
import { loadSession, logout } from '../src/lib/auth.ts'
import { streamChat, takeEvents } from '../src/lib/chat.ts'
import { createKey, loadKeys } from '../src/lib/keys.ts'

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

test('only usable keys are offered, and the token is the caller\'s', async () => {
  const group = { id: 1, name: 'g', platform: 'anthropic' }
  const key = { id: 1, key: 'sk-1', name: 'k', status: 'active', expires_at: null, group }
  serve(() =>
    ok({
      items: [
        key,
        { ...key, id: 2, group: null },
        { ...key, id: 3, expires_at: '2020-01-01T00:00:00Z' },
        { ...key, id: 4, status: 'disabled' },
      ],
    }),
  )
  assert.deepEqual((await loadKeys('session')).map(({ id }) => id), [1])
  assert.equal(calls[0]!.headers.Authorization, 'Bearer session')
})

test('creating a key sends only a name and a group, with an idempotency key', async () => {
  serve(() => ok({ id: 9 }))
  await createKey('session', 'My key', 3)
  assert.equal(calls[0]!.method, 'POST')
  assert.deepEqual(calls[0]!.body, { name: 'My key', group_id: 3 })
  assert.match(calls[0]!.headers['Idempotency-Key']!, /^[0-9a-f-]{36}$/)
})

const stream = (...parts: string[]) =>
  serve(() => new Response(new ReadableStream({
    start(controller) {
      for (const part of parts) controller.enqueue(new TextEncoder().encode(part))
      controller.close()
    },
  })))
const chat = async () => {
  let text = ''
  const end = await streamChat(
    { key: 'sk-1', model: 'm', messages: [{ role: 'user', content: 'hi' }], signal: new AbortController().signal },
    (part) => (text += part),
  )
  return { text, end }
}
const delta = (content: string, finish: string | null = null) =>
  `data: ${JSON.stringify({ choices: [{ delta: { content }, finish_reason: finish }] })}\n\n`

test('events split across chunks are joined', () => {
  assert.deepEqual(takeEvents('data: a\r\n\r\ndata: b'), { events: ['a'], rest: 'data: b' })
})

test('a streamed reply reports how it ended', async () => {
  const first = delta('你好')
  stream(first.slice(0, 20), first.slice(20), delta('！', 'stop'), 'data: [DONE]\n\n')
  assert.deepEqual(await chat(), { text: '你好！', end: 'done' })
  stream(delta('一半', 'length'), 'data: [DONE]\n\n')
  assert.deepEqual(await chat(), { text: '一半', end: 'length' })
  stream(delta('一半'))
  assert.deepEqual(await chat(), { text: '一半', end: 'interrupted' })
})

test('an upstream error is shown with its own message', async () => {
  serve(() => Response.json({ error: { message: 'Insufficient balance' } }, { status: 403 }))
  await assert.rejects(chat(), /Insufficient balance/)
  stream('data: {"error":{"message":"overloaded"}}\n\n')
  await assert.rejects(chat(), /overloaded/)
})
