import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'

const read = (path: string) => readFileSync(new URL(`../${path}`, import.meta.url))

test('the pictures of the sign-in pages are those of the site', () => {
  for (const name of ['dusk.png', 'pet.png']) {
    assert.ok(read(`public/site/console-1/${name}`).equals(read(`src/assets/${name}`)), `${name}: copy it to a new console directory`)
  }
})

test('the stylesheet of the sign-in pages loads nothing from elsewhere and follows sub2api', () => {
  const css = read('public/site/console-1/style.css').toString()
  const urls = [...css.matchAll(/url\('([^']+)'\)/g)].map((match) => match[1])
  assert.deepEqual([...new Set(urls)].sort(), ['dusk.png', 'pet.png'])
  assert.doesNotMatch(css, /@import|https?:/)
  const layout = read('../src/sub2api/frontend/src/components/layout/AuthLayout.vue').toString()
  for (const name of ['min-h-screen', 'max-w-md', 'card-glass']) assert.ok(layout.includes(name), `AuthLayout.vue has no ${name}`)
})
