import { useEffect, useState, useSyncExternalStore, type ReactNode } from 'react'
import { checksumsHref, formatBytes, formatMB, isEdge, isHandheld, isOtherComputer, loadRelease, type ClientRelease } from '../lib/client.ts'
import { apiOrigin, pages } from '../lib/links.ts'
import { useLinkedSection } from '../motion.ts'
import { Copy } from './Copy.tsx'
import { Icon } from './Icon.tsx'

const TEXT = {
  zh: {
    title: 'Windows 客户端',
    download: '下载 Windows 客户端',
    system: (size: string) => `Windows 10 / 11（64 位），约 ${size}`,
    handheld: ['客户端要在 Windows 电脑上安装：在电脑上打开 ', '。'],
    copy: '复制网址',
    started: ['已开始下载。下载好后双击安装包，再照下面做。没有开始？', '再点一次'],
    install: '怎么安装',
    edge: '浏览器拦住时：点文件旁边的「…」→「保留」→「显示更多」→「仍然保留」。',
    browser: '浏览器提醒时，选「保留」。',
    steps: ['出现蓝色窗口：点「更多信息」→「仍要运行」。', '按提示点「下一步」「安装」「完成」，打开客户端，点「登录 / 注册」，再在网页上点「允许」。'],
    warning: { title: 'Windows 已保护你的电脑', more: '更多信息', stop: '不运行', run: '仍要运行', first: '先点「更多信息」', then: '再点「仍要运行」', note: '示意图' },
    unsigned: '安装包还没有代码签名，所以 Windows 会提醒。请只从本站下载。',
    details: '版本和校验（可选）',
    check: '想确认文件没有被改动过，可以核对它的「指纹」SHA-256：在 PowerShell 里输入 Get-FileHash，按一下空格，把安装包拖进窗口，按回车，看结果和这里显示的是否一致（不分大小写）。',
    checksums: '校验文件 SHA256SUMS.txt',
    version: '版本',
    date: '发布日期',
    size: '大小',
    bytes: (size: number) => `${formatBytes(size)} 字节`,
  },
  en: {
    title: 'Windows client',
    download: 'Download the Windows client',
    system: (size: string) => `Windows 10 / 11 (64-bit), about ${size}`,
    handheld: ['The client is installed on a Windows computer: open ', ' there.'],
    copy: 'Copy the address',
    started: ['The download has started. Double-click the installer when it is ready, then follow these steps. Nothing happened? ', 'Try again'],
    install: 'How to install',
    edge: 'If the browser stops it: "…" next to the file → Keep → Show more → Keep anyway.',
    browser: 'If the browser warns you, choose Keep.',
    steps: ['Blue window: More info → Run anyway.', 'Click through the installer, open the client, click "Log in or sign up", then "Allow" on the web page.'],
    warning: { title: 'Windows protected your PC', more: 'More info', stop: "Don't run", run: 'Run anyway', first: 'First "More info"', then: 'Then "Run anyway"', note: 'Illustration' },
    unsigned: 'The installer is not code-signed yet, so Windows warns you. Get it from this site only.',
    details: 'Version and checksum (optional)',
    check: 'To make sure that the file was not changed, you can compare its fingerprint, the SHA-256: in PowerShell, type Get-FileHash and a space, drag the installer into the window, press Enter, and compare the result with the one shown here (capital and small letters do not matter).',
    checksums: 'Checksum file SHA256SUMS.txt',
    version: 'Version',
    date: 'Released',
    size: 'Size',
    bytes: (size: number) => `${formatBytes(size)} bytes`,
  },
} as const

export const clientTitle = (language: keyof typeof TEXT) => TEXT[language].title

/** The places in the articles of the docs that name the client. They go through innerHTML: constants only. */
export const CLIENT_IN_DOCS = {
  zh: {
    lede: '装好客户端、登录、充值，就能对话。用终端的看后面的 Claude Code 部分。',
    start: '<li><b>下载客户端并登录。</b>在 Windows 电脑上<a href="#client">下载客户端</a>，装好后打开，点「登录 / 注册」，再在网页上点「允许」。</li>\n',
    works: '；还有本站的 <a href="#client">Windows 客户端</a>，它内置了 Claude Code',
    update: '用 Windows 客户端的，<a href="#client">重新下载并安装客户端</a>。',
  },
  en: {
    lede: 'Install the client, sign in, top up, and chat. For the terminal, see the Claude Code part further down.',
    start: '<li><b>Get the client and sign in.</b> On a Windows computer, <a href="#en-client">get the client</a>, install and open it, click "Log in or sign up", then "Allow" on the web page.</li>\n',
    works: ', and the <a href="#en-client">Windows client</a> of this site, which has Claude Code built in',
    update: 'With the Windows client, <a href="#en-client">get and install the newest one</a>. ',
  },
} as const

// One request for all parts of a page that ask.
let request: Promise<ClientRelease | null> | undefined

/** The published client; `undefined` while loading, `null` when there is none. */
function useClientState() {
  const [release, setRelease] = useState<ClientRelease | null>()
  useEffect(() => {
    void (request ??= loadRelease()).then(setRelease)
  }, [])
  return release
}

/** The published client; `null` while loading too, so callers show nothing. */
export const useClientRelease = () => useClientState() ?? null

// Set by the first click on any download link of the page. Nobody can tell whether the download has ended.
let started = false
const watchers = new Set<() => void>()
const watchStarted = (watcher: () => void) => {
  watchers.add(watcher)
  return () => void watchers.delete(watcher)
}

/** Starts the file and leads to what to do with it. */
function DownloadLink({ release, className, children }: { release: ClientRelease; className?: string; children: ReactNode }) {
  const show = () => {
    started = true
    watchers.forEach((watcher) => watcher())
    document.querySelector('.clientSection')?.scrollIntoView()
  }
  return (
    <a className={className} href={release.href} onClick={show}>
      {children}
    </a>
  )
}

/** A drawing of the window Windows shows for an unsigned installer, before and after "More info". The steps say the same in words. */
function Warning({ text, open = false }: { text: (typeof TEXT)[keyof typeof TEXT]['warning']; open?: boolean }) {
  return (
    <div className="installPicture">
      <div className="installWindow">
        <strong>{text.title}</strong>
        {!open && <span className="target link">{text.more}</span>}
        <div>
          {open && <span className="target">{text.run}</span>}
          <span>{text.stop}</span>
        </div>
      </div>
      <p>
        {open ? `2. ${text.then}` : `1. ${text.first}`} <small>{text.note}</small>
      </p>
    </div>
  )
}

const onHandheld = () => isHandheld(navigator.userAgent, navigator.maxTouchPoints)

// The values come from a file on the server: show them as JSX text only, never through innerHTML.
export function ClientDownload({ release, language = 'zh', id, className = '' }: { release: ClientRelease; language?: keyof typeof TEXT; id: string; className?: string }) {
  const text = TEXT[language]
  const handheld = onHandheld()
  const clicked = useSyncExternalStore(watchStarted, () => started)
  useLinkedSection(id)
  return (
    <section className={`clientSection ${className}`} id={id}>
      <h2>{text.title}</h2>
      <div className="clientCard">
        {handheld ? (
          <>
            <p>
              {text.handheld[0]}
              <strong>{new URL(apiOrigin).host}</strong>
              {text.handheld[1]}
            </p>
            <Copy value={apiOrigin} label={text.copy} language={language} />
          </>
        ) : (
          <DownloadLink className="button primary" release={release}>
            {text.download}
          </DownloadLink>
        )}
        <span>{text.system(formatMB(release.size))}</span>
      </div>
      <p className="clientStarted" role="status">
        {clicked && (
          <>
            {text.started[0]}
            <DownloadLink release={release}>{text.started[1]}</DownloadLink>
          </>
        )}
      </p>
      <h3>{text.install}</h3>
      <ol className="installSteps">
        {[isEdge(navigator.userAgent) ? text.edge : text.browser, ...text.steps].map((step) => (
          <li key={step}>{step}</li>
        ))}
      </ol>
      <div className="installPictures" aria-hidden="true">
        <Warning text={text.warning} />
        <Warning text={text.warning} open />
      </div>
      <p className="note">{text.unsigned}</p>
      {!handheld && (
        <details className="clientFacts">
          <summary>{text.details}</summary>
          <dl>
            <dt>{text.version}</dt>
            <dd>{release.version}</dd>
            <dt>{text.date}</dt>
            <dd>{release.date}</dd>
            <dt>{text.size}</dt>
            <dd>{text.bytes(release.size)}</dd>
            <dt>SHA-256</dt>
            <dd>
              <code>{release.sha256}</code>
            </dd>
          </dl>
          <p>
            <a href={checksumsHref}>{text.checksums}</a>
          </p>
          <p>{text.check}</p>
        </details>
      )}
    </section>
  )
}

/** The two buttons in the first screen of the home page. `account` leads to the console. */
export function HeroButtons({ account: [label, href] }: { account: readonly [string, string] }) {
  const release = useClientRelease()
  if (release && !onHandheld() && !isOtherComputer(navigator.userAgent)) {
    return (
      <>
        <DownloadLink className="button primary" release={release}>
          下载 Windows 版
        </DownloadLink>
        <a className="button" href={href}>
          {label}
        </a>
      </>
    )
  }
  return (
    <>
      <a className="button primary" href={href}>
        {label}
      </a>
      {!release ? (
        <a className="button" href={pages.docs}>
          查看接入文档
        </a>
      ) : onHandheld() ? (
        <Copy className="button" value={apiOrigin} label="复制网址，到电脑上打开" failed={`在电脑上打开 ${new URL(apiOrigin).host}`} />
      ) : (
        <a className="button" href="/docs.html#claude-mac">
          终端教程
        </a>
      )}
    </>
  )
}

/** The line under those buttons. Its row is there from the start, so that nothing moves when the size is known. */
export function ClientLine() {
  const release = useClientState()
  if (release === null || onHandheld() || isOtherComputer(navigator.userAgent)) return null
  return <p className="note clientLine">{release && `Windows 10 / 11　·　约 ${formatMB(release.size)}`}</p>
}

/** The second sentence of the home page; `children` when there is no client. Its row is kept free while loading. */
export function ClientSentence({ children }: { children: ReactNode }) {
  const release = useClientState()
  return release === null ? children : <span style={{ visibility: release ? undefined : 'hidden' }}>注册、充值、装好客户端，登录就能和 Claude 对话。</span>
}

/** What the pet says instead of sending everybody to a key and the terminal. */
export const CLIENT_PET = '注册、充值、装好客户端，登录就能用了。'

/** The last two of the four steps. */
export const ClientSteps = () => (
  <>
    <li>
      <Icon name="puzzle" />
      <h3>下载客户端</h3>
      <p>
        <a href="#client">下载 Windows 客户端</a>，在 Windows 10 或 11 的电脑上安装。
      </p>
    </li>
    <li>
      <Icon name="terminal" />
      <h3>登录并开始对话</h3>
      <p>打开客户端，点「登录 / 注册」，在网页上点「允许」，就能对话。</p>
    </li>
  </>
)

/** The second way, below the steps. */
export const TerminalWay = () => (
  <p className="note">
    用 Mac / Linux，或者想在终端里用 Claude Code？看<a href="/docs.html#claude">终端教程</a>。Cherry Studio 等其他聊天软件不能用，<a href="/docs.html#why">了解原因</a>。
  </p>
)

export function ClientHint() {
  return (
    useClientRelease() && (
      <p className="muted">
        想直接对话？<a href="/#client">使用 Windows 客户端</a>，登录账号就能选择模型。
      </p>
    )
  )
}

export const MockTitle = () => (useClientRelease() ? 'Fluxgate 客户端' : 'Claude Code')
