import assert from 'node:assert/strict'
import test from 'node:test'
import { formatBytes, formatMB, isEdge, isHandheld, isOtherComputer, loadRelease, parseRelease } from '../src/lib/client.ts'
import { BAD_CLIENTS, CLIENT } from './client-fixtures.ts'

const ORIGIN = 'https://fluxgate.tech'
const URL_ = `${ORIGIN}/client/latest.json`
Object.defineProperty(globalThis, 'location', { configurable: true, value: { origin: ORIGIN } })

const release = { version: '9.8.7', sha256: CLIENT.sha256, size: 264344933, date: '2026-12-24', href: '/client/Fluxgate-Setup-9.8.7-x64.exe' }

let request: { url: unknown; init: RequestInit | undefined }
function answer(body: BodyInit | null, { status = 200, type = 'application/json', url = URL_ } = {}) {
  const response = new Response(body, { status, headers: { 'content-type': type } })
  Object.defineProperty(response, 'url', { value: url })
  globalThis.fetch = async (input, init) => {
    request = { url: input, init }
    return response
  }
}

test('a valid manifest gives the values and an address built by the site', () => {
  assert.deepEqual(parseRelease(CLIENT), release)
  assert.deepEqual(parseRelease({ ...CLIENT, url: 'https://other.example/a.exe', href: 'javascript:a()' }), release)
  assert.ok(parseRelease({ ...CLIENT, version: '1234.0.9999', file: 'Fluxgate-Setup-1234.0.9999-x64.exe' }))
  assert.ok(parseRelease({ ...CLIENT, size: 4 * 1024 ** 3, date: '2028-02-29' }))
})

test('a manifest with any wrong field is refused', () => {
  const versioned = (version: string) => ({ version, file: `Fluxgate-Setup-${version}-x64.exe` })
  const bad: Record<string, unknown>[] = [
    ...['1.0', '1.0.0.0', '1.0.0-beta', 'v1.0.0', '1.0.0\n', ' 1.0.0', '12345.0.0', '0.12345.0', '0.0.12345', '1..0', '', '１.0.0', '../1.0.0'].map(versioned),
    { version: 1 },
    ...['Fluxgate-Setup-9.8.6-x64.exe', 'fluxgate-setup-9.8.7-x64.exe', 'Fluxgate-Setup-9.8.7-x64.exe\n', 'Fluxgate-Setup-9.8.7-x64.exe?a', '../Fluxgate-Setup-9.8.7-x64.exe', '//other.example/Fluxgate-Setup-9.8.7-x64.exe', 'Fluxgate-Setup-9x8x7-x64.exe', '', 7, [CLIENT.file]].map((file) => ({ file })),
    ...['', 'a'.repeat(63), 'a'.repeat(65), 'g'.repeat(64), 'A'.repeat(64), `A${'a'.repeat(63)}`, `${'a'.repeat(64)}\n`, 1].map((sha256) => ({ sha256 })),
    ...['264344933', 0, -1, 1.5, NaN, Infinity, 4 * 1024 ** 3 + 1, 2 ** 53, null, true].map((size) => ({ size })),
    ...['2026-02-30', '2026-13-01', '2027-02-29', '2026-00-10', '2026-1-2', '2026/12/24', '2026-12-24T00:00:00Z', '24-12-2026', '', 20261224].map((date) => ({ date })),
  ]
  for (const changes of bad) assert.equal(parseRelease({ ...CLIENT, ...changes }), null, JSON.stringify(changes))
  for (const field of Object.keys(CLIENT)) assert.equal(parseRelease({ ...CLIENT, [field]: undefined }), null, `${field} missing`)
  for (const value of [null, undefined, 'text', 1, [], [CLIENT], {}]) assert.equal(parseRelease(value), null)
})

test('the manifest is requested without cookies, cache, or redirects to another host', async () => {
  answer(JSON.stringify(CLIENT), { type: 'Application/JSON; charset=utf-8' })
  assert.deepEqual(await loadRelease(), release)
  assert.equal(request.url, '/client/latest.json')
  assert.deepEqual(request.init, { mode: 'same-origin', cache: 'no-store', credentials: 'omit' })
})

test('an answer that is not a small JSON manifest from this origin is refused', async () => {
  for (const [why, { status, type, body, redirect }] of Object.entries(BAD_CLIENTS)) {
    if (redirect) answer(JSON.stringify(CLIENT), { url: 'https://other.example/client/latest.json' })
    else answer(body!, { status, type })
    assert.equal(await loadRelease(), null, why)
  }
  answer('not found', { status: 404 })
  assert.equal(await loadRelease(), null)
  answer(null)
  assert.equal(await loadRelease(), null)
  answer(new Uint8Array([0x22, 0xff, 0x22]))
  assert.equal(await loadRelease(), null)
  globalThis.fetch = async () => Promise.reject(new TypeError('Failed to fetch'))
  assert.equal(await loadRelease(), null)
})

test('the body limit is 4096 bytes, and reading stops there', async () => {
  const padded = (length: number) => {
    const text = JSON.stringify({ ...CLIENT, note: '' })
    return text.replace('"note":""', `"note":"${'x'.repeat(length - text.length)}"`)
  }
  answer(padded(4096))
  assert.deepEqual(await loadRelease(), release)
  answer(padded(4097))
  assert.equal(await loadRelease(), null)

  let sent = 0
  answer(new ReadableStream({ pull: (controller) => void (sent++, controller.enqueue(new Uint8Array(1024).fill(32))) }))
  assert.equal(await loadRelease(), null)
  assert.ok(sent < 10, `${sent} KiB were read`)
})

test('phones and tablets get no installer, computers do', () => {
  const chrome = 'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0'
  for (const [agent, touchPoints] of [
    ['Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 Version/18.5 Mobile/15E148 Safari/604.1', 5],
    ['Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Version/18.5 Safari/605.1.15', 5],
    [`Mozilla/5.0 (Linux; Android 15) ${chrome} Mobile Safari/537.36 MicroMessenger/8.0`, 5],
    [`Mozilla/5.0 (Linux; Android 15) ${chrome} Safari/537.36`, 10],
    [`Mozilla/5.0 (Phone; OpenHarmony 5.0) ${chrome} ArkWeb/4.1 Mobile`, 5],
  ] as const) assert.ok(isHandheld(agent, touchPoints), agent)
  for (const [agent, touchPoints] of [
    [`Mozilla/5.0 (Windows NT 10.0; Win64; x64) ${chrome} Safari/537.36`, 10],
    [`Mozilla/5.0 (Windows NT 10.0; WOW64) ${chrome} Safari/537.36 MicroMessenger/7.0 WindowsWechat`, 0],
    [`Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) ${chrome} Safari/537.36`, 0],
    [`Mozilla/5.0 (X11; Linux x86_64) ${chrome} Safari/537.36`, 0],
  ] as const) assert.ok(!isHandheld(agent, touchPoints), agent)
})

test('the browser and the system are told apart', () => {
  const chrome = 'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36'
  assert.ok(isEdge(`Mozilla/5.0 (Windows NT 10.0; Win64; x64) ${chrome} Edg/143.0.0.0`))
  assert.ok(!isEdge(`Mozilla/5.0 (Windows NT 10.0; Win64; x64) ${chrome}`))
  assert.ok(!isOtherComputer(`Mozilla/5.0 (Windows NT 10.0; Win64; x64) ${chrome}`))
  for (const system of ['Macintosh; Intel Mac OS X 10_15_7', 'X11; Linux x86_64']) assert.ok(isOtherComputer(`Mozilla/5.0 (${system}) ${chrome}`), system)
})

test('the size is shown in bytes and whole MB', () => {
  assert.equal(formatBytes(264344933), '264,344,933')
  assert.equal(formatMB(264344933), '252 MB')
})
