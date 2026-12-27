import { useEffect, useMemo, useRef, useState } from 'react'
import { CLIENT_IN_DOCS, ClientDownload, clientTitle, useClientRelease } from '../components/ClientDownload.tsx'
import { Icon } from '../components/Icon.tsx'
import { Pet } from '../components/Pet.tsx'
import { mount } from '../mount.tsx'
import chinese from '../docs/zh.html?raw'
import english from '../docs/en.html?raw'
import clientChinese from '../docs/client-zh.html?raw'
import clientEnglish from '../docs/client-en.html?raw'
import { discountLabel, discountLabelEn, plazaDiscount } from '../lib/plaza.ts'
import { CNY_PER_USD } from '../lib/price.ts'
import { useSite } from '../session.tsx'

// The articles are plain HTML files in src/docs: edit those to change the text.
// Each <h2 id> starts a section, which gives the table of contents and the search.
// What is about the client is in the client-*.html files and CLIENT_IN_DOCS, and is shown only while a client is published.
type Language = 'zh' | 'en'
interface Section {
  id: string
  /** Of all its headings, for links into the middle of a section. */
  ids: string[]
  title: string
  html: string
  text: string
}

const LANGUAGE_KEY = 'fluxgate-docs-lang'
const TEXT = {
  zh: {
    title: '文档',
    lede: 'Fluxgate 让你在 Claude Code 里按用量使用 Claude 模型。目前只支持 Claude Code，原因见下面的说明。',
    search: '搜索文档',
    toc: '本页目录',
    empty: '没有匹配的内容。',
    copy: '复制',
    copied: '已复制',
    other: 'English',
    pet: ['报错了？看看「常见错误」。', '密钥要保密，别贴到聊天里。', '把我拎起来试试？'],
  },
  en: {
    title: 'Documentation',
    lede: 'Fluxgate lets you use Claude models in Claude Code and pay for what you use. Only Claude Code is supported; the reason is explained below.',
    search: 'Search the docs',
    toc: 'On this page',
    empty: 'Nothing matches your search.',
    copy: 'Copy',
    copied: 'Copied',
    other: '中文',
    pet: ['Something failed? See “Common errors”.', 'Keep your key to yourself.', 'Try picking me up!'],
  },
} as const

function parse(html: string, copy: string): Section[] {
  const template = document.createElement('template')
  template.innerHTML = html
  for (const title of template.content.querySelectorAll('.code > b')) {
    const button = document.createElement('button')
    button.type = 'button'
    button.className = 'copy'
    button.textContent = copy
    title.after(button)
  }
  const sections: HTMLElement[] = []
  for (const node of [...template.content.children]) {
    if (node.tagName === 'H2') sections.push(document.createElement('section'))
    sections.at(-1)?.append(node)
  }
  return sections.map((section) => {
    const heading = section.querySelector('h2')!
    const ids = [...section.querySelectorAll('[id]')].map((element) => element.id)
    return { id: heading.id, ids, title: heading.textContent, html: section.innerHTML, text: section.textContent.toLowerCase() }
  })
}

/** Fills in {{discount}}, a sentence that is left out while the discount is unknown, {{cnyRate}}, and the places that name the client. */
// The values end up in innerHTML unescaped, so they may only come from numbers or constants in the code.
function buildArticles(share: number | null, client: boolean): Record<Language, Section[]> {
  const fill = (html: string, language: Language, discount: string) =>
    html
      .replaceAll('{{discount}}', discount)
      .replaceAll('{{cnyRate}}', String(CNY_PER_USD))
      .replaceAll('{{clientStart}}', client ? CLIENT_IN_DOCS[language].start : '')
      .replaceAll('{{clientWorks}}', client ? CLIENT_IN_DOCS[language].works : '')
      .replaceAll('{{clientKeys}}', client ? CLIENT_IN_DOCS[language].keys : '')
      .replaceAll('{{clientUpdate}}', client ? CLIENT_IN_DOCS[language].update : '')
  const article = (language: Language, html: string, clientHtml: string, discount: string) => {
    const [start, ...rest] = parse(fill(html, language, discount), TEXT[language].copy)
    return [start!, ...(client ? parse(clientHtml, TEXT[language].copy) : []), ...rest]
  }
  return {
    zh: article('zh', chinese, clientChinese, share == null ? '' : `全部模型${discountLabel(share)}。`),
    en: article('en', english, clientEnglish, share == null ? '' : `All models cost ${discountLabelEn(share)}. `),
  }
}

const headings = buildArticles(null, true)

/** Wraps every occurrence of `query` in <mark>. */
function highlight(root: HTMLElement, query: string) {
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT)
  const nodes: Text[] = []
  while (walker.nextNode()) nodes.push(walker.currentNode as Text)
  for (let node of nodes) {
    for (let at = node.data.toLowerCase().indexOf(query); at >= 0; at = node.data.toLowerCase().indexOf(query)) {
      const match = node.splitText(at)
      node = match.splitText(query.length)
      const mark = document.createElement('mark')
      match.replaceWith(mark)
      mark.append(match)
    }
  }
}

function Article({ section, query }: { section: Section; query: string }) {
  const element = useRef<HTMLElement>(null)
  useEffect(() => {
    element.current!.innerHTML = section.html
    if (query) highlight(element.current!, query)
  }, [section, query])
  return <section ref={element} />
}

/** The section id in the address, or '' when there is none or it is not valid percent-encoding. */
function linkedId(): string {
  try {
    return decodeURIComponent(location.hash.slice(1))
  } catch {
    return ''
  }
}

/** The client's own section, which is no article. */
const CLIENT_ID = { zh: 'client', en: 'en-client' }

const languageOf = (id: string): Language | null => {
  return (['zh', 'en'] as const).find((language) => id === CLIENT_ID[language] || headings[language].some((section) => section.ids.includes(id))) ?? null
}

function initialLanguage(): Language {
  const linked = languageOf(linkedId())
  if (linked) return linked
  try {
    return localStorage.getItem(LANGUAGE_KEY) === 'en' ? 'en' : 'zh'
  } catch {
    return 'zh'
  }
}

function Docs() {
  const share = plazaDiscount(useSite().plaza)
  const [language, setLanguage] = useState(initialLanguage)
  const [search, setSearch] = useState('')
  const text = TEXT[language]
  const query = search.trim().toLowerCase()
  const published = useClientRelease()
  const articles = useMemo(() => buildArticles(share, published !== null), [share, published])
  const release = published && clientTitle(language).toLowerCase().includes(query) ? published : null
  const releaseId = CLIENT_ID[language]
  const sections = useMemo(
    () => articles[language].filter((section) => section.text.includes(query)),
    [articles, language, query],
  )
  // The client comes right after the first section.
  const releaseAt = sections[0]?.id === articles[language][0]!.id ? 1 : 0
  const contents = sections.map(({ id, title }) => ({ id, title }))
  if (release) contents.splice(releaseAt, 0, { id: releaseId, title: clientTitle(language) })

  useEffect(() => {
    document.documentElement.lang = language === 'en' ? 'en' : 'zh-CN'
  }, [language])

  useEffect(() => {
    // The browser cannot find the target of a deep link before React renders it.
    const reveal = () => {
      const id = linkedId()
      const linked = languageOf(id)
      if (!linked) return
      setLanguage(linked)
      setSearch('')
      requestAnimationFrame(() => document.getElementById(id)?.scrollIntoView())
    }
    reveal()
    window.addEventListener('hashchange', reveal)
    return () => window.removeEventListener('hashchange', reveal)
    // Again when the client's sections appear: they stand above most of the others and may hold the target.
  }, [published])

  // Marks the section being read in the table of contents.
  const [reading, setReading] = useState('')
  useEffect(() => {
    const update = () => {
      const headings = [...document.querySelectorAll('.docsBody h2[id], .docsBody > section[id]')]
      // The last section is often too short to reach the top of the window.
      const atEnd = window.scrollY > 0 && window.innerHeight + window.scrollY >= document.documentElement.scrollHeight - 2
      const current = atEnd ? headings.at(-1) : headings.filter((heading) => heading.getBoundingClientRect().top < 140).at(-1)
      setReading(current?.id ?? '')
    }
    update()
    window.addEventListener('scroll', update, { passive: true })
    return () => window.removeEventListener('scroll', update)
  }, [sections, release])

  const switchLanguage = () => {
    const next = language === 'zh' ? 'en' : 'zh'
    setLanguage(next)
    history.replaceState(null, '', location.pathname)
    try {
      localStorage.setItem(LANGUAGE_KEY, next)
    } catch {
      // Storage may be blocked; the switch still applies to this visit.
    }
  }

  const copyCode = async (event: React.MouseEvent) => {
    const button = (event.target as Element).closest<HTMLButtonElement>('.code > .copy')
    const code = button?.parentElement?.querySelector('pre')?.textContent
    if (!button || !code) return
    await navigator.clipboard.writeText(code).then(
      () => (button.textContent = text.copied),
      () => undefined,
    )
    window.setTimeout(() => (button.textContent = text.copy), 1600)
  }

  return (
    <main className="page docs">
      <nav className="toc" aria-label={text.toc}>
        {contents.map(({ id, title }) => (
          <a key={id} href={`#${id}`} aria-current={reading === id ? 'true' : undefined}>
            {title}
          </a>
        ))}
      </nav>
      <div className="docsBody" onClick={(event) => void copyCode(event)}>
        <div className="filters">
          <input type="search" value={search} onChange={(event) => setSearch(event.target.value)} placeholder={text.search} aria-label={text.search} />
          <button type="button" className="button small" onClick={switchLanguage}>
            {text.other}
          </button>
        </div>
        <h1 className="withIcon">
          <Icon name="book" />
          {text.title}
        </h1>
        <p className="lede">{text.lede}</p>
        {sections.slice(0, releaseAt).map((section) => (
          <Article key={section.id} section={section} query={query} />
        ))}
        {/* Outside the articles, whose text goes through innerHTML. */}
        {release && <ClientDownload release={release} language={language} id={releaseId} />}
        {sections.slice(releaseAt).map((section) => (
          <Article key={section.id} section={section} query={query} />
        ))}
        {!sections.length && !release && <p className="state">{text.empty}</p>}
      </div>
      <Pet lines={text.pet} language={language} />
    </main>
  )
}

mount(<Docs />)
