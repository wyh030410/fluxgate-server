// Writes the colours of the site over those of the console (sub2api), rule by rule, from its own built stylesheets.
// sub2api itself is not changed. Run it again after every sub2api upgrade and give the result a new directory name:
//   node scripts/console-colors.mjs <address of the console> <output file>
import { writeFileSync } from 'node:fs'

const COOL = ['f8fafc', 'f1f5f9', 'e2e8f0', 'cbd5e1', '94a3b8', '64748b', '475569', '334155', '1e293b', '0f172a', '020617']
const GRAY = ['f9fafb', 'f3f4f6', 'e5e7eb', 'd1d5db', '9ca3af', '6b7280', '4b5563', '374151', '1f2937', '111827', '030712']
const TEAL = ['f0fdfa', 'ccfbf1', '99f6e4', '5eead4', '2dd4bf', '14b8a6', '0d9488', '0f766e', '115e59', '134e4a', '042f2e']
const WARM = ['faf9f5', 'f3f1ea', 'e6e3d9', 'd3d0c5', 'b0aea5', '98958b', '5c5750', '45413b', '2b2a26', '201f1c', '1a1917']
const CLAY = ['fdf3ee', 'fbe3d8', 'f6c9b6', 'f0ae93', 'e99b7d', 'e08a6b', 'c2643f', '9c4d30', '743a26', '4d2a1e', '2e1a13']
const map = new Map([COOL, GRAY].flatMap((from) => from.map((hex, i) => [hex, WARM[i]])).concat(TEAL.map((hex, i) => [hex, CLAY[i]])))
const triple = (hex) => [0, 2, 4].map((i) => parseInt(hex.slice(i, i + 2), 16))
const byTriple = new Map([...map].map(([from, to]) => [triple(from).join(), triple(to)]))

export function recolor(value) {
  return value
    .replace(/#([0-9a-f]{6})([0-9a-f]{2})?\b/gi, (all, hex, alpha = '') => (map.has(hex.toLowerCase()) ? `#${map.get(hex.toLowerCase())}${alpha}` : all))
    .replace(/rgba?\(\s*(\d+)[ ,]+(\d+)[ ,]+(\d+)/g, (all, r, g, b) => {
      const to = byTriple.get([r, g, b].join())
      return to ? all.replace(/\d+[ ,]+\d+[ ,]+\d+/, to.join(all.includes(',') ? ',' : ' ')) : all
    })
}

/** The blocks of a stylesheet: [what stands before the brace, what stands inside]. */
function* blocks(css) {
  let start = 0
  for (let i = 0; i < css.length; i++) {
    const c = css[i]
    if (c === '\\') i++
    else if (c === '"' || c === "'") { while (css[++i] !== c) if (css[i] === '\\') i++ }
    else if (c === ';') start = i + 1
    else if (c === '{') {
      const head = css.slice(start, i).trim(), from = i + 1
      for (let depth = 1; depth;) {
        const d = css[++i]
        if (d === undefined) throw new Error(`unclosed block: ${head.slice(0, 80)}`)
        if (d === '\\') i++
        else if (d === '"' || d === "'") { while (css[++i] !== d) if (css[i] === '\\') i++ }
        else if (d === '{') depth++
        else if (d === '}') depth--
      }
      yield [head, css.slice(from, i)]
      start = i + 1
    }
  }
}

function declarations(body) {
  const out = []
  let depth = 0, start = 0
  for (let i = 0; i <= body.length; i++) {
    if (body[i] === '(') depth++
    else if (body[i] === ')') depth--
    else if (i === body.length || (body[i] === ';' && !depth)) { out.push(body.slice(start, i)); start = i + 1 }
  }
  return out.filter(Boolean)
}

/** Pages load their own stylesheets later than ours: one element more in the selector keeps our colours on top. */
function heavier(selectors) {
  const parts = []
  let depth = 0, start = 0
  for (let i = 0; i <= selectors.length; i++) {
    if (selectors[i] === '\\') i++
    else if ('(['.includes(selectors[i] ?? ' ')) depth++
    else if (')]'.includes(selectors[i] ?? ' ')) depth--
    else if (i === selectors.length || (selectors[i] === ',' && !depth)) { parts.push(selectors.slice(start, i)); start = i + 1 }
  }
  return parts.map((part) => part.replace(/(::[\w-]+(\([^)]*\))?(:[\w-]+)*)?$/, ':not(fg)$1')).join()
}

export function colorRules(css, late = false) {
  let out = ''
  for (const [head, body] of blocks(css.replace(/\/\*[\s\S]*?\*\//g, ''))) {
    if (/^@(media|supports|layer|container)/.test(head)) {
      const inner = colorRules(body, late)
      if (inner) out += `${head}{${inner}}`
    } else if (!head.startsWith('@')) {
      const changed = declarations(body).filter((d) => recolor(d) !== d)
      if (changed.length) out += `${late ? heavier(head) : head}{${changed.map(recolor).join(';')}}`
    }
  }
  return out
}

if (process.argv[1] && import.meta.url.endsWith(process.argv[1].replaceAll('\\', '/').split('/').pop())) {
  const [, , origin, file] = process.argv
  const get = async (path) => {
    const response = await fetch(new URL(path, origin))
    if (!response.ok) throw new Error(`${path}: ${response.status}`)
    return response.text()
  }
  const html = await get('/login')
  const first = [...html.matchAll(/\/assets\/[\w.-]+\.css/g)].map((m) => m[0])
  const main = html.match(/\/assets\/index-[\w-]+\.js/)?.[0]
  if (!main || !first.length) throw new Error('This is not the console.')
  const rest = [...(await get(main)).matchAll(/assets\/[\w.-]+\.css/g)].map((m) => `/${m[0]}`)
  const sheets = [...new Set([...first, ...rest])]
  let css = ''
  for (const sheet of sheets) css += colorRules(await get(sheet), !first.includes(sheet))
  writeFileSync(file, `/* Made by scripts/console-colors.mjs from ${main.split('/').pop()}: do not edit. */\n${css}\n`)
  console.log(`${sheets.length} stylesheets read, ${css.length} characters written`)
}
