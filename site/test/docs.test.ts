import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import path from 'node:path'
import test from 'node:test'
import { fill } from '../src/lib/fill.ts'

test('values are put into the docs exactly as written', () => {
  assert.equal(fill('<p>{{a}}, {{b}}, {{a}}</p>', { a: '$&$$1', b: `<img src="x" onerror='y'>&` }), '<p>$&amp;$$1, &lt;img src=&quot;x&quot; onerror=&#39;y&#39;&gt;&amp;, $&amp;$$1</p>')
})

test('the WeChat ID has the form of a WeChat ID', () => {
  const source = readFileSync(path.resolve(import.meta.dirname, '../src/components/TopUp.tsx'), 'utf8')
  const id = /^export const WECHAT = '(.*)'$/m.exec(source.replaceAll('\r\n', '\n'))?.[1]
  // 6 to 20 letters, digits, _ or -, starting with a letter.
  assert.match(id ?? '', /^[A-Za-z][A-Za-z0-9_-]{5,19}$/)
})
