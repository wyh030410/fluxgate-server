import assert from 'node:assert/strict'
import test from 'node:test'
import { ConnectError, KEY_GROUP, KEY_NAME, maskEmail, obtainKey, parseRequest } from '../src/lib/connect.ts'

const ORIGIN = 'https://site.example'
const STATE = 'a'.repeat(43)
const search = (outer: string, token = 'jwt') => `?${new URLSearchParams({ user_id: '7', token, src_url: outer })}`
const outer = (query: string) => `${ORIGIN}/custom/desktop?${query}`

test('a valid request is read from the outer address', () => {
  assert.deepEqual(parseRequest(search(outer(`fg_v=1&fg_port=50123&fg_state=${STATE}`)), ORIGIN), { token: 'jwt', port: 50123, state: STATE })
})

test('anything else is refused, and the message never contains the token', () => {
  const good = `fg_v=1&fg_port=50123&fg_state=${STATE}`
  const cases: Record<string, string> = {
    empty: '',
    'no token': `?${new URLSearchParams({ src_url: outer(good) })}`,
    'opened from the menu': search(`${ORIGIN}/custom/desktop`),
    'other origin': search(`https://evil.example/custom/desktop?${good}`),
    'origin lookalike': search(`https://site.example.evil.example/?${good}`),
    'not a URL': search('nonsense'),
    'version 2': search(outer(good.replace('fg_v=1', 'fg_v=2'))),
    'repeated port': search(outer(`${good}&fg_port=50124`)),
    'short state': search(outer(good.slice(0, -1))),
    'state with other characters': search(outer(`fg_v=1&fg_port=50123&fg_state=${'%22'.repeat(43)}`)),
  }
  for (const port of ['80', '1023', '65536', '0x5000', '5e4', '50123@evil.example', '050123', '', '-5000', '50123%0A']) {
    cases[`port ${port}`] = search(outer(good.replace('50123', port)))
  }
  for (const [name, value] of Object.entries(cases)) {
    assert.throws(() => parseRequest(value, ORIGIN), (error) => error instanceof ConnectError && !error.message.includes('jwt'), name)
  }
})

const key = { id: 5, key: 'sk-5', name: KEY_NAME, status: 'active', expires_at: null }
function serve(keys: object[], groups: object[] = []) {
  const calls: { url: string; method: string; body?: unknown }[] = []
  globalThis.fetch = async (url, init = {}) => {
    const method = init.method ?? 'GET'
    calls.push({ url: String(url), method, ...(init.body ? { body: JSON.parse(String(init.body)) } : {}) })
    const data = String(url).includes('/groups/') ? groups : method === 'POST' ? { ...key, id: 99 } : { items: keys }
    return Response.json({ code: 0, message: 'success', data })
  }
  return calls
}

test('the oldest key with exactly this name is reused', async () => {
  const calls = serve([{ ...key, id: 1, name: `${KEY_NAME} 2` }, key, { ...key, id: 6 }])
  assert.equal((await obtainKey('jwt')).id, 5)
  assert.equal(calls.length, 1)
  assert.match(calls[0]!.url, /search=Fluxgate\+Agent&page_size=1000&sort_by=created_at&sort_order=asc$/)
})

test('an unusable key is reported, never replaced', async () => {
  for (const change of [{ status: 'disabled' }, { status: 'quota_exhausted' }, { status: 'expired' }, { expires_at: '2020-01-01T00:00:00Z' }]) {
    const calls = serve([{ ...key, ...change }])
    await assert.rejects(obtainKey('jwt'), (error) => error instanceof ConnectError && error.keysPage)
    assert.equal(calls.length, 1)
  }
})

test('a new key is created only in the agreed group', async () => {
  const calls = serve([], [{ id: 1, name: 'other' }, { id: 2, name: KEY_GROUP }])
  assert.equal((await obtainKey('jwt')).id, 99)
  assert.deepEqual(calls.at(-1), { url: '/api/v1/keys', method: 'POST', body: { name: KEY_NAME, group_id: 2 } })

  const refused = serve([], [{ id: 1, name: 'other' }])
  await assert.rejects(obtainKey('jwt'), ConnectError)
  assert.ok(refused.every(({ method }) => method === 'GET'))
})

test('the email is masked', () => {
  assert.equal(maskEmail('alice@example.com'), 'a***@example.com')
  assert.equal(maskEmail('broken'), '***')
})
