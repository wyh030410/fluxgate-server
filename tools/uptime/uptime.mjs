// The watcher outside the server (.github/workflows/uptime.yml). Asks <site>/health and <site>/status.json and
// writes one of the results below to GITHUB_OUTPUT. The workflow has one step per result; their names are how
// a later run reads back what this one found. Two kinds of fault: down (no answer, or no current state) and
// problem (the site answers, the server reports a problem). No packages.
import { execFileSync } from 'node:child_process'
import { appendFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'

export const STEPS = {
  healthy: 'Site is healthy',
  down: 'Report that the site is down',
  problem: 'Report a problem on the server',
  'down-again': 'Outage already reported',
  'problem-again': 'Problem already reported'
}
export const MAX_AGE_MS = 20 * 60_000
export const REPEAT_MS = 3 * 3600_000

const down = (text) => ({ kind: 'down', text })

/** The fault of one look at the site, { kind, text }, or null. health and status: { code, body }. */
export function findFault(health, status, now) {
  if (health.code !== 200) return down(`/health answered ${health.code || 'nothing'}`)
  if (status.code !== 200) return down(`/status.json answered ${status.code || 'nothing'}`)
  let s
  try {
    s = JSON.parse(status.body)
  } catch {
    return down('/status.json is not JSON')
  }
  if (s?.state !== 'ok' && s?.state !== 'problem') return down('/status.json has no known state')
  const time = typeof s.time === 'string' ? Date.parse(s.time) : NaN
  // also a time in the future: a wrong clock would hide a stopped monitor
  if (!(Math.abs(now - time) <= MAX_AGE_MS)) return down('/status.json is not current')
  return s.state === 'problem' ? { kind: 'problem', text: 'the server reports a problem' } : null
}

/** Looks up to `tries` times; one good look is enough, and the site is down only if every look says so. */
export async function look(site, { get = httpGet, tries = 3, wait = 20_000, clock = Date.now } = {}) {
  let least
  for (let i = 0; i < tries; i++) {
    if (i) await new Promise((r) => setTimeout(r, wait))
    const fault = findFault(await get(`${site}/health`), await get(`${site}/status.json`), clock())
    if (!fault) return null
    console.log(`look ${i + 1}: ${fault.text}`)
    if (least?.kind !== 'problem') least = fault
  }
  return least
}

async function httpGet(url) {
  try {
    const res = await fetch(url, { redirect: 'manual', signal: AbortSignal.timeout(15_000) })
    return { code: res.status, body: await res.text() }
  } catch {
    return { code: 0, body: '' }
  }
}

/** What an earlier run found, from its jobs; null when it did not get that far (cancelled, runner fault). */
export function outcome(jobs) {
  const steps = jobs.flatMap((j) => j.steps ?? [])
  const ended = (name, conclusion) => steps.some((s) => s.name === name && s.conclusion === conclusion)
  return Object.keys(STEPS).find((k) => ended(STEPS[k], k === 'down' || k === 'problem' ? 'failure' : 'success')) ?? null
}

/** True when a fault of this kind was reported less than 3 hours ago and lasts since. A problem is also covered by
 *  the report of an outage. An outage is covered only by its own report: any run that found the site up, with a
 *  problem or without, ends it. runs: newest first. */
export function alreadyReported(kind, runs, jobsOf, now) {
  for (const run of runs) {
    if (now - Date.parse(run.created_at) > REPEAT_MS) return false
    const found = outcome(jobsOf(run.id))
    if (found === 'healthy') return false
    if (found === 'down' || (found === 'problem' && kind === 'problem')) return true
    if (kind === 'down' && found?.startsWith('problem')) return false
  }
  return false
}

const gh = (path) => JSON.parse(execFileSync('gh', ['api', path], { encoding: 'utf8', timeout: 30_000 }))

async function main(env) {
  const fault = await look(env.SITE)
  let result = 'healthy'
  if (fault) {
    result = fault.kind
    try {
      const base = `repos/${env.GITHUB_REPOSITORY}/actions`
      const branch = encodeURIComponent(env.GITHUB_REF_NAME)
      const { workflow_runs: runs } = gh(`${base}/workflows/uptime.yml/runs?branch=${branch}&status=completed&per_page=50`)
      if (alreadyReported(fault.kind, runs, (id) => gh(`${base}/runs/${id}/jobs`).jobs, Date.now())) result += '-again'
    } catch {
      console.log('earlier runs could not be read: the fault is reported')
    }
  }
  console.log(`result: ${result}`)
  appendFileSync(env.GITHUB_OUTPUT, `result=${result}\n`)
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) await main(process.env)
