import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
// @ts-expect-error a plain script without types
import { colorRules } from '../scripts/console-colors.mjs'

const read = (path: string) => readFileSync(new URL(`../${path}`, import.meta.url))
const own = (name: string) => read(`public/site/console-4/${name}`).toString()
const sub2api = (path: string) => read(`../src/sub2api/frontend/src/${path}`).toString()

test('the pictures of the console are those of the site', () => {
  for (const name of ['dusk.png', 'pet.png', 'cloud-1.png', 'card-petals.png']) {
    assert.ok(read(`public/site/console-4/${name}`).equals(read(`src/assets/${name}`)), `${name}: copy it to a new console directory`)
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
  const script = own('console.js').toString().replace(mark, '')
  assert.ok(read('src/lib/clientLogin.ts').toString().includes("RETURN = 'fg-client-login-return'"))
  assert.doesNotMatch(script, /fetch\(|new XMLHttpRequest|\.send\(|setRequestHeader|sendBeacon|WebSocket|innerHTML|auth_token|getItem|cookie/)
  const contact = script.match(/CONTACT = '(\w+)'/)?.[1]
  assert.ok(contact && read('src/components/TopUp.tsx').toString().includes(contact))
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
