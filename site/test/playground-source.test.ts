// The playground handles the user's API key and shows model output, so every
// file it loads is parsed and checked. This runs here, not in tools/site-check,
// because it needs the TypeScript compiler from node_modules.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import path from 'node:path'
import test from 'node:test'
import ts from 'typescript'

const SITE = path.resolve(import.meta.dirname, '..')
const ENTRY = 'src/pages/playground.tsx'
const PACKAGES = ['react', 'react-dom', 'react-dom/client']

const FORBIDDEN =
  /innerHTML|outerHTML|insertAdjacentHTML|setHTMLUnsafe|createContextualFragment|document\.write|srcdoc|DOMParser|marked|markdown-it|react-markdown|\beval\(|new Function|console\.|window\.open|location\.(?:href\s*=|assign|replace)|\blocation\s*=(?!=)|\bcaches\b|createElement|import\.meta/i
const STORAGE = /localStorage|sessionStorage|indexedDB|document\.cookie/
// Only the login module and the theme button touch browser storage.
const USES_STORAGE = ['src/lib/auth.ts', 'src/components/Header.tsx']

const ADDRESS = /^(?:href|src|action|formAction|xlinkHref)$/
const LINK = /^(?:pages|consolePaths)\.\w+$/
/** A fixed address: a string, or a constant from lib/links.ts. */
const isFixed = (name: string, value: string, file: string) =>
  /^(?:"[^"]*"|'[^']*')$/.test(value) ||
  LINK.test(value) ||
  // The navigation bar's links come from NAV, which a test below checks.
  (file === 'src/components/Header.tsx' && name === 'href' && value === 'href')

/** The modules a file loads, whichever way the import is written, and what it must not contain. */
function inspect(file: string, text: string) {
  const imports: string[] = []
  const problems: string[] = []
  const report = (what: string) => problems.push(`${file}: ${what}`)
  const forbidden = FORBIDDEN.exec(text)
  if (forbidden) report(forbidden[0])
  if (!USES_STORAGE.includes(file) && STORAGE.test(text)) report('browser storage')

  const source = ts.createSourceFile(file, text, ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX)
  const visit = (node: ts.Node) => {
    let target: ts.Expression | undefined
    if (ts.isImportDeclaration(node) || ts.isExportDeclaration(node)) target = node.moduleSpecifier
    if (ts.isCallExpression(node) && node.expression.kind === ts.SyntaxKind.ImportKeyword) target = node.arguments[0]
    if (target) {
      if (ts.isStringLiteralLike(target)) imports.push(target.text)
      else report(`computed import ${target.getText()}`)
    }
    if (ts.isJsxSpreadAttribute(node)) report(`spread attributes ${node.getText()}`)
    if (ts.isJsxAttribute(node) && ADDRESS.test(node.name.getText())) {
      const { initializer } = node
      const value = initializer && ts.isJsxExpression(initializer) ? initializer.expression : initializer
      if (!value || !isFixed(node.name.getText(), value.getText(), file)) report(`dynamic address ${node.getText()}`)
    }
    ts.forEachChild(node, visit)
  }
  visit(source)
  return { imports, problems }
}

test('the playground shows plain text only and never stores a key', () => {
  const files = new Set([ENTRY])
  for (const file of files) {
    const { imports, problems } = inspect(file, readFileSync(path.join(SITE, file), 'utf8'))
    assert.deepEqual(problems, [])
    for (const target of imports) {
      if (!target.startsWith('.')) assert.ok(PACKAGES.includes(target), `${file} imports ${target}`)
      else if (!target.endsWith('.css')) files.add(path.posix.join(path.posix.dirname(file), target))
    }
  }
  for (const file of ['src/lib/keys.ts', 'src/lib/auth.ts', 'src/lib/chat.ts', 'src/components/Header.tsx']) assert.ok(files.has(file), file)
  assert.deepEqual(Object.keys(JSON.parse(readFileSync(path.join(SITE, 'package.json'), 'utf8')).dependencies), ['react', 'react-dom'])
})

test('the navigation bar only links to addresses from lib/links.ts', () => {
  const file = 'src/components/Header.tsx'
  const source = ts.createSourceFile(file, readFileSync(path.join(SITE, file), 'utf8'), ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX)
  const lists: ts.Expression[] = []
  const visit = (node: ts.Node) => {
    if (ts.isVariableDeclaration(node) && node.name.getText() === 'NAV' && node.initializer) lists.push(node.initializer)
    ts.forEachChild(node, visit)
  }
  visit(source)
  assert.equal(lists.length, 1)
  const list = ts.isAsExpression(lists[0]!) ? lists[0].expression : lists[0]!
  assert.ok(ts.isArrayLiteralExpression(list) && list.elements.length > 0, 'NAV is not a list')
  for (const entry of list.elements) {
    assert.ok(ts.isArrayLiteralExpression(entry) && entry.elements.length === 2, entry.getText())
    assert.match(entry.elements[1]!.getText(), LINK)
  }
})

test('the check recognises every import form and each forbidden construct', () => {
  const { imports } = inspect(
    'src/x.tsx',
    `import a from './a.ts'\nimport b from "./b.ts"\nimport './c.ts'\nexport { d } from './d.ts'\nconst e = () => import('./e.ts')\nconst f = import(\`./f.ts\`)`,
  )
  assert.deepEqual(imports, ['./a.ts', './b.ts', './c.ts', './d.ts', './e.ts', './f.ts'])
  for (const bad of [
    'import(name)',
    '<a href={turn.reply}>x</a>',
    '<a href={`${turn.reply}`}>x</a>',
    '<a {...link}>x</a>',
    '<form action={url} />',
    '<p dangerouslySetInnerHTML={{ __html: x }} />',
    'range.createContextualFragment(x)',
    'node.setHTMLUnsafe(x)',
    'window.open(x)',
    'location.href = x',
    'location = x',
    'window.location=x',
    "caches.open('x')",
    "localStorage.setItem('x', key)",
  ]) {
    assert.notDeepEqual(inspect('src/x.tsx', bad).problems, [], bad)
  }
  // The exception for the navigation bar covers href only.
  assert.notDeepEqual(inspect('src/components/Header.tsx', '<img src={href} />').problems, [])
  assert.deepEqual(inspect('src/x.tsx', '<a href={pages.models}>x</a>; <img src="/brand/logo.svg" />').problems, [])
})
