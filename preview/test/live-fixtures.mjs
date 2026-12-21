// Run with: node test/live-fixtures.mjs
// Starts an isolated Vite instance, proves pages/assets stay healthy while the
// pricing endpoint changes, and always terminates its own child process.
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { once } from 'node:events'

const port = 4187
const base = `http://127.0.0.1:${port}`
const child = spawn(process.execPath, ['node_modules/vite/bin/vite.js', '--host', '127.0.0.1', '--port', String(port), '--bypass-lock'], { stdio: ['ignore', 'pipe', 'pipe'], shell: false })
let output = ''
child.stdout.on('data', d => output += d)
child.stderr.on('data', d => output += d)
async function waitFor(url) {
  for (let i = 0; i < 60; i++) { try { const r = await fetch(url); if (r.ok) return r } catch {} await new Promise(r => setTimeout(r, 100)) }
  throw new Error(`server did not become healthy: ${output}`)
}
async function waitForStatus(url, status) {
  for (let i = 0; i < 60; i++) { try { const r = await fetch(url); if (r.status === status) return r } catch {} await new Promise(r => setTimeout(r, 100)) }
  throw new Error(`endpoint did not return ${status}: ${url}`)
}
try {
  for (const page of ['/preview/', '/preview/models.html', '/preview/docs.html']) assert.equal((await waitFor(base + page)).status, 200)
  for (const [fixture, expected] of [['normal', 200], ['empty', 200], ['error', 500], ['timeout', 504]]) {
    await waitForStatus(`${base}/mock/pricing?fixture=${fixture}`, expected)
    assert.equal((await fetch(base + '/preview/models.html?fixture=' + fixture)).status, 200, `${fixture} page`)
  }
  console.log('live-fixtures: pages and assets stayed 200 for normal, empty, error and timeout pricing responses')
} finally {
  child.kill()
  if (!child.killed) await once(child, 'exit')
}
