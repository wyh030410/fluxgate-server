import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
// @ts-expect-error a plain script without types
import { colorRules } from '../scripts/console-colors.mjs'
import { isHandheld, parseRelease } from '../src/lib/client.ts'
import { CNY_PER_USD } from '../src/lib/price.ts'
import { BAD_CLIENTS, CLIENT } from './client-fixtures.ts'

const read = (path: string) => readFileSync(new URL(`../${path}`, import.meta.url))
const own = (name: string) => read(`public/site/console-6/${name}`).toString()
const sub2api = (path: string) => read(`../src/sub2api/frontend/src/${path}`).toString()

test('the pictures of the console are those of the site', () => {
  for (const name of ['dusk.png', 'pet.png', 'cloud-1.png', 'card-petals.png']) {
    assert.ok(read(`public/site/console-6/${name}`).equals(read(`src/assets/${name}`)), `${name}: copy it to a new console directory`)
  }
})

test('the look of the console loads nothing from elsewhere and follows sub2api', () => {
  const css = own('style.css')
  const urls = [...css.matchAll(/url\('([^']+)'\)/g)].map((match) => match[1])
  assert.deepEqual([...new Set(urls)].sort(), ['card-petals.png', 'cloud-1.png', 'dusk.png', 'icons.png', 'pet.png'])
  for (const name of ['style.css', 'colors.css']) assert.doesNotMatch(own(name), /@import|https?:/)
  const expected: [string, string[]][] = [
    ['components/layout/AuthLayout.vue', ['min-h-screen', 'max-w-md', 'card-glass']],
    ['components/layout/AppSidebar.vue', ['class="sidebar"', 'sidebar-header', 'sidebar-header-collapsed', 'sidebar-section', 'mt-auto', '@click="toggleTheme"']],
    ['components/layout/AppHeader.vue', ['glass sticky', "path: '/model-plaza'", ':aria-label="t(\'common.userMenu\')"']],
    ['components/user/profile/ProfileIdentityBindingsSection.vue', ['-status`', '-action`', 'badge-gray']],
    ['views/user/KeysView.vue', ['data-tour="key-form-provider"', ':disabled="provider.count === 0"']],
  ]
  for (const [file, parts] of expected) for (const part of parts) assert.ok(sub2api(file).includes(part), `${file} has no ${part}`)
})

test('the script of the console sends nothing and gives the same contact as the site', () => {
  // The one thing it reads: the mark that the user came from /connect.html to sign in (src/lib/clientLogin.ts).
  const mark = "sessionStorage.getItem('fg-client-login-return')"
  // And the one file it asks for: which client is published.
  const manifest = "fetch('/client/latest.json', { cache: 'no-store', credentials: 'omit', redirect: 'error', signal: AbortSignal.timeout(5000) })"
  assert.ok(own('console.js').includes(manifest))
  const script = own('console.js').replace(mark, '').replace(manifest, '')
  assert.ok(read('src/lib/clientLogin.ts').toString().includes("RETURN = 'fg-client-login-return'"))
  assert.doesNotMatch(script, /fetch\(|new XMLHttpRequest|\.send\(|setRequestHeader|sendBeacon|WebSocket|innerHTML|auth_token|getItem|cookie/)
  const contact = script.match(/CONTACT = '(\w+)'/)?.[1]
  const dialog = read('src/components/TopUp.tsx').toString()
  assert.ok(contact && dialog.includes(contact))
  assert.equal(Number(script.match(/CNY_PER_USD = ([\d.]+)/)?.[1]), CNY_PER_USD, 'the rate of the top-up window')
  // The same message to send, with the amount left open.
  const message = (source: string) => source.match(/`(你好，我要给 Fluxgate 充值。登录邮箱：)\$\{[^}]+\}(，金额：____ 元。)`/)?.slice(1)
  assert.ok(message(script))
  assert.deepEqual(message(script), message(dialog))
})

test('the console takes a client for published by the rules of the site', () => {
  const source = own('console.js').match(/function isRelease\([\s\S]*?\n {2}\}/)![0]
  const isRelease = new Function(`${source}; return isRelease`)() as (manifest: unknown) => boolean
  const changed = (changes: Record<string, unknown>) => ({ ...CLIENT, ...changes })
  const manifests: unknown[] = [
    CLIENT, null, undefined, 'text', 1, [], {},
    ...Object.keys(CLIENT).flatMap((field) => [undefined, null, 1, '', [CLIENT[field as keyof typeof CLIENT]], `${CLIENT[field as keyof typeof CLIENT]}\n`].map((value) => changed({ [field]: value }))),
    ...['1.0', '1.0.0.0', 'v1.0.0', '12345.0.0', '1234.0.9999'].map((version) => changed({ version, file: `Fluxgate-Setup-${version}-x64.exe` })),
    ...[0, -1, 1.5, 4 * 1024 ** 3, 4 * 1024 ** 3 + 1].map((size) => changed({ size })),
    ...['2026-02-30', '2026-13-01', '2028-02-29'].map((date) => changed({ date })),
    ...Object.values(BAD_CLIENTS).flatMap(({ body }) => (body?.startsWith('{') ? [JSON.parse(body)] : [])),
  ]
  for (const manifest of manifests) assert.equal(isRelease(manifest), parseRelease(manifest) !== null, JSON.stringify(manifest))
  assert.ok(isRelease(CLIENT))
})

test('the console tells phones from computers by the rule of the site', () => {
  const rule = own('console.js').match(/const HANDHELD = (.*)/)![1]
  const inConsole = new Function('navigator', `return ${rule}`)
  for (const userAgent of ['iPhone Mobile/15E148', 'Linux; Android 15', 'OpenHarmony 5.0', 'Macintosh; Intel Mac OS X', 'Windows NT 10.0', 'X11; Linux x86_64']) {
    for (const maxTouchPoints of [0, 1, 5]) assert.equal(inConsole({ userAgent, maxTouchPoints }), isHandheld(userAgent, maxTouchPoints), userAgent)
  }
})

test('the hints on the sign-in pages follow the pages of sub2api', () => {
  const routes = sub2api('router/index.ts')
  for (const path of ['/login', '/register', '/email-verify', '/forgot-password']) assert.ok(routes.includes(`path: '${path}'`), path)
  assert.ok(sub2api('views/auth/LoginView.vue').includes('to="/forgot-password"'))
  assert.ok(sub2api('views/auth/RegisterView.vue').includes('type="email"'))
  assert.ok(sub2api('components/auth/EmailOAuthButtons.vue').includes("'Google'"))
})

test('the cache hit rate uses the formula and the figures of the console', () => {
  assert.ok(sub2api('components/charts/TokenUsageTrend.vue').includes('d.input_tokens + d.cache_read_tokens + d.cache_creation_tokens'))
  assert.ok(sub2api('api/usage.ts').includes("'/usage/dashboard/stats'"))
  for (const name of ['total_input_tokens', 'total_cache_creation_tokens', 'total_cache_read_tokens', 'today_cache_read_tokens']) assert.ok(sub2api('api/usage.ts').includes(name), name)
})

test('the first steps use figures the console asks for itself', () => {
  assert.ok(sub2api('api/auth.ts').includes("'/auth/me'"))
  for (const name of ['total_requests', 'total_api_keys']) assert.ok(sub2api('api/usage.ts').includes(name), name)
})

test('colours: only the console\'s own hues change, and late stylesheets stay below ours', () => {
  assert.equal(colorRules('.a{color:#14b8a6;margin:0}.b{color:red}'), '.a{color:#e08a6b}')
  assert.equal(colorRules('@media (min-width:1px){.a:is(.dark *){background:rgb(30 41 59 / .5)}}'), '@media (min-width:1px){.a:is(.dark *){background:rgb(43 42 38 / .5)}}')
  assert.equal(colorRules('.a,.b::before{color:#0f172a80}', true), '.a:not(fg),.b:not(fg)::before{color:#201f1c80}')
  assert.doesNotMatch(own('colors.css'), /20 184 166|#14b8a6|30 41 59|#1e293b/)
})
