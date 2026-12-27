import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import test from 'node:test'
import { alreadyReported, findFault, look, outcome, STEPS } from './uptime.mjs'

const now = Date.parse('2026-12-27T12:00:00Z')
const up = { code: 200, body: '{"status":"ok"}' }
const file = (state, time) => ({ code: 200, body: JSON.stringify({ state, time }) })
const good = file('ok', '2026-12-27T11:56:00Z')
const problem = file('problem', '2026-12-27T11:56:00Z')

test('healthy: both answer, state ok, time current', () => {
  assert.equal(findFault(up, good, now), null)
  assert.equal(findFault(up, file('ok', '2026-12-27T11:40:00Z'), now), null)
})

test('every other answer is a fault: down, or a problem on the server', () => {
  for (const [name, health, status] of [
    ['health 502', { code: 502, body: '' }, good],
    ['health redirect', { code: 302, body: '' }, good],
    ['no answer', { code: 0, body: '' }, good],
    ['status 404', up, { code: 404, body: '' }],
    ['HTML of the console', up, { code: 200, body: '<!doctype html><title>x</title>' }],
    ['JSON null', up, { code: 200, body: 'null' }],
    ['an old problem', up, file('problem', '2026-12-27T11:39:59Z')],
    ['unknown state', up, file('fine', '2026-12-27T11:56:00Z')],
    ['older than 20 minutes', up, file('ok', '2026-12-27T11:39:59Z')],
    ['far in the future', up, file('ok', '2026-12-27T13:00:00Z')],
    ['no time', up, file('ok', undefined)],
    ['time is a number', up, file('ok', now)],
    ['time is no date', up, file('ok', 'yesterday')]
  ]) assert.equal(findFault(health, status, now)?.kind, 'down', name)
  assert.equal(findFault(up, problem, now).kind, 'problem')
  assert.equal(findFault({ code: 502, body: '' }, problem, now).kind, 'down')
})

test('look: one good look is enough, else a fault after all tries', async () => {
  let n = 0
  const flaky = async (url) => (url.endsWith('/health') ? (++n < 3 ? { code: 502, body: '' } : up) : good)
  assert.equal(await look('https://site.test', { get: flaky, wait: 0, clock: () => now }), null)
  assert.equal(n, 3)
  n = 0
  const down = async (url) => { if (url.endsWith('/health')) n++; return { code: 0, body: '' } }
  assert.deepEqual(await look('https://site.test', { get: down, wait: 0, clock: () => now }),
    { kind: 'down', text: '/health answered nothing' })
  assert.equal(n, 3)
})

test('look: down only if every look says so', async () => {
  for (const upAt of [1, 2, 3]) {
    let n = 0
    const get = async (url) => (url.endsWith('/health') ? (++n === upAt ? up : { code: 502, body: '' }) : problem)
    assert.equal((await look('https://site.test', { get, wait: 0, clock: () => now })).kind, 'problem', `up at look ${upAt}`)
  }
})

// jobs as the API gives them: the step of the result ran, the others were skipped
const jobs = (kind) => [{ steps: Object.entries(STEPS).map(([k, name]) => ({
  name, conclusion: k !== kind ? 'skipped' : ['down', 'problem'].includes(k) ? 'failure' : 'success' })) }]
const reported = (kind, ...history) => alreadyReported(kind,
  history.map(([, minutes], id) => ({ id, created_at: new Date(now - minutes * 60_000).toISOString() })),
  (id) => jobs(history[id][0]), now)

test('outcome of an earlier run', () => {
  for (const kind of Object.keys(STEPS)) assert.equal(outcome(jobs(kind)), kind)
  assert.equal(outcome([{ steps: [{ name: 'Look at the site', conclusion: 'failure' }] }]), null)
  assert.equal(outcome([{}]), null)
})

test('a lasting fault is reported once in 3 hours', () => {
  for (const k of ['down', 'problem']) {
    const again = `${k}-again`
    assert.equal(reported(k), false)
    assert.equal(reported(k, ['healthy', 10]), false)
    assert.equal(reported(k, [k, 10], ['healthy', 20]), true)
    assert.equal(reported(k, [again, 10], [again, 20], [k, 30]), true)
    assert.equal(reported(k, [again, 10], ['healthy', 20], [k, 30]), false, 'a healthy run came after')
    assert.equal(reported(k, [again, 10], [k, 181]), false, 'last report over 3 hours ago')
    assert.equal(reported(k, ['other', 10], [k, 20]), true, 'a cancelled run says nothing')
    assert.equal(reported(k, ['other', 10], ['healthy', 20]), false)
  }
})

test('a problem never hides an outage', () => {
  assert.equal(reported('down', ['problem', 10]), false)
  assert.equal(reported('down', ['problem-again', 10], ['problem', 20]), false)
  assert.equal(reported('down', ['problem-again', 10], ['down', 20]), false, 'the site was up between two outages')
  assert.equal(reported('down', ['down', 10], ['problem', 20]), true)
})

test('what is left after a reported outage is not reported again', () => {
  assert.equal(reported('problem', ['down', 10]), true)
  assert.equal(reported('problem', ['problem-again', 10], ['down-again', 20], ['down', 30]), true)
  assert.equal(reported('problem', ['problem-again', 10], ['down', 181]), false)
})

test('the workflow has a step for each result', () => {
  const yml = readFileSync(new URL('../../.github/workflows/uptime.yml', import.meta.url), 'utf8').replace(/\r/g, '')
  for (const [kind, name] of Object.entries(STEPS)) {
    assert.ok(yml.includes(`- name: ${name}\n        if: steps.look.outputs.result == '${kind}'\n`), name)
  }
  for (const kind of ['down', 'problem']) assert.match(yml, new RegExp(`name: ${STEPS[kind]}\\n.*\\n\\s+run: .*exit 1\\n`))
})
