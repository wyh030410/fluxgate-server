import { useEffect, useState } from 'react'
import { checksumsHref, formatBytes, formatMiB, isHandheld, loadRelease, type ClientRelease } from '../lib/client.ts'
import { apiOrigin, consolePaths } from '../lib/links.ts'
import { useLinkedSection } from '../motion.ts'
import { Copy } from './Copy.tsx'
import { Icon } from './Icon.tsx'

const TEXT = {
  zh: {
    title: 'Windows 客户端',
    connect: ['装好后点「在浏览器中登录」，用网站账号登录就能用，不用复制密钥。也可以在网站控制台', '创建 API 密钥', '，粘贴到客户端里。不要把密钥发给任何人，Fluxgate 不会向你索要密钥。'],
    download: '下载 Windows 客户端',
    handheld: ['客户端要在 Windows 电脑上安装：在电脑上打开 ', '。'],
    copy: '复制网址',
    others: ['客户端只有 Windows 版，Mac 和 Linux 请看', '终端教程', '。'],
    terminal: '/docs.html#claude-mac',
    about: '适用于 64 位 Windows 10 和 11。客户端内置 Claude Code，所以同样可以使用 Fluxgate。',
    install: '怎么安装',
    steps: [
      '下载后双击安装包。浏览器如果提示「通常不会下载」，点文件旁边的「…」，选「保留」；如果又弹出提示，点「显示更多」，再点「仍然保留」。',
      '如果弹出蓝色窗口「Windows 已保护你的电脑」，点「更多信息」，再点「仍要运行」。',
      '按提示装好后打开客户端，点「Log in」，再点「在浏览器中登录」，在网页上点「允许」。账号里有余额就能开始对话。',
    ],
    warning: { title: 'Windows 已保护你的电脑', more: '更多信息', stop: '不运行', run: '仍要运行', first: '先点「更多信息」', then: '再点「仍要运行」', note: '示意图' },
    unsigned: '出现蓝色窗口，是因为安装包还没有代码签名，Windows 会显示「未知发布者」。请只从本站下载。',
    check: '想确认文件没有被改动过，可以核对它的「指纹」SHA-256：在 PowerShell 里输入 Get-FileHash，按一下空格，把安装包拖进窗口，按回车，看结果和这里显示的是否一致（不分大小写）。',
    checksums: '校验文件 SHA256SUMS.txt',
    version: '版本',
    date: '发布日期',
    size: '大小',
    bytes: (size: number) => `${formatBytes(size)} 字节，约 ${formatMiB(size)}`,
  },
  en: {
    title: 'Windows client',
    connect: ['After installing, sign in with your website account in the browser; there is no key to copy. You can also ', 'create an API key', ' in the website console and paste it into the client. Do not send your key to anyone. Fluxgate will never ask you for it.'],
    download: 'Download the Windows client',
    handheld: ['The client is installed on a Windows computer: open ', ' there.'],
    copy: 'Copy the address',
    others: ['The client is for Windows only. On a Mac or Linux, follow the ', 'guide for the terminal', '.'],
    terminal: '/docs.html#en-claude-mac',
    about: 'For 64-bit Windows 10 and 11. The client has Claude Code built in, so it works with Fluxgate too.',
    install: 'How to install',
    steps: [
      'Double-click the installer you downloaded. If the browser says it is not commonly downloaded, open the "…" menu next to the file and choose "Keep". If another warning appears, click "Show more", then "Keep anyway".',
      'If a blue window says "Windows protected your PC", click "More info", then "Run anyway".',
      'Follow the installer, open the client, click "Log in", then "Sign in with the browser" (在浏览器中登录), and click "Allow" on the page. You can start chatting once your account has a balance.',
    ],
    warning: { title: 'Windows protected your PC', more: 'More info', stop: "Don't run", run: 'Run anyway', first: 'First "More info"', then: 'Then "Run anyway"', note: 'Illustration' },
    unsigned: 'The blue window appears because the installer is not code-signed yet, so Windows shows an unknown publisher. Get it from this site only.',
    check: ' To make sure that the file was not changed, you can compare its fingerprint, the SHA-256: in PowerShell, type Get-FileHash and a space, drag the installer into the window, press Enter, and compare the result with the one shown here (capital and small letters do not matter).',
    checksums: 'Checksum file SHA256SUMS.txt',
    version: 'Version',
    date: 'Released',
    size: 'Size',
    bytes: (size: number) => `${formatBytes(size)} bytes, about ${formatMiB(size)}`,
  },
} as const

export const clientTitle = (language: keyof typeof TEXT) => TEXT[language].title

/** The places in the articles of the docs that name the client. They go through innerHTML: constants only. */
export const CLIENT_IN_DOCS = {
  zh: {
    start: '在 Windows 电脑上，最简单的办法是<a href="#client">下载客户端</a>：装好后登录账号就能对话，不用创建密钥。',
    works: '；还有本站的 <a href="#client">Windows 客户端</a>，它内置了 Claude Code',
    keys: '<p>只用 Windows 客户端的，可以跳过这一段，登录时会自动准备好密钥。</p>\n',
    update: '用 Windows 客户端的，<a href="#client">重新下载并安装客户端</a>。',
  },
  en: {
    start: 'On a Windows computer, the easiest way is to <a href="#en-client">get the client</a>: install it, sign in and chat. You need no key. ',
    works: ', and the <a href="#en-client">Windows client</a> of this site, which has Claude Code built in',
    keys: '<p>If you only use the Windows client, skip this part. Signing in there takes care of the key.</p>\n',
    update: 'With the Windows client, <a href="#en-client">get and install the newest one</a>. ',
  },
} as const

// One request for all parts of a page that ask.
let request: Promise<ClientRelease | null> | undefined

/** The published client; `null` while loading and when there is none, so callers show nothing. */
export function useClientRelease() {
  const [release, setRelease] = useState<ClientRelease | null>(null)
  useEffect(() => {
    void (request ??= loadRelease()).then(setRelease)
  }, [])
  return release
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
export function ClientDownload({ release, language = 'zh', id, className }: { release: ClientRelease; language?: keyof typeof TEXT; id: string; className?: string }) {
  const text = TEXT[language]
  const [before, link, after] = text.connect
  const handheld = onHandheld()
  useLinkedSection(id)
  return (
    <section className={className} id={id}>
      <h2>{text.title}</h2>
      <p>{text.about}</p>
      <p>
        {before}
        <a href={consolePaths.keys}>{link}</a>
        {after}
      </p>
      <div className="clientCard">
        <div className="clientLinks">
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
            <a className="button primary" href={release.href}>
              {text.download}
            </a>
          )}
          {!handheld && <a href={checksumsHref}>{text.checksums}</a>}
        </div>
        <dl>
          <dt>{text.version}</dt>
          <dd>{release.version}</dd>
          <dt>{text.date}</dt>
          <dd>{release.date}</dd>
          <dt>{text.size}</dt>
          <dd>{text.bytes(release.size)}</dd>
          {!handheld && (
            <>
              <dt>SHA-256</dt>
              <dd>
                <code>{release.sha256}</code>
              </dd>
            </>
          )}
        </dl>
      </div>
      <p className="note">
        {text.others[0]}
        <a href={text.terminal}>{text.others[1]}</a>
        {text.others[2]}
      </p>
      <h3>{text.install}</h3>
      <ol className="installSteps">
        {text.steps.map((step) => (
          <li key={step}>{step}</li>
        ))}
      </ol>
      <div className="installPictures" aria-hidden="true">
        <Warning text={text.warning} />
        <Warning text={text.warning} open />
      </div>
      <p className="note">
        {text.unsigned}
        {!handheld && text.check}
      </p>
    </section>
  )
}

/** The button in the first screen of the home page. */
export function ClientButton() {
  return (
    useClientRelease() && (
      <a className="button" href="#client">
        {onHandheld() ? '客户端（Windows 电脑）' : '下载 Windows 版'}
      </a>
    )
  )
}

/** The line under those buttons. */
export function ClientLine() {
  const release = useClientRelease()
  return (
    release && (
      <p className="note">
        <strong>Windows {release.version}</strong>　·　Windows 10/11 64 位　·　内置 Claude Code
      </p>
    )
  )
}

/** What the home page says instead of sending everybody to a key and the terminal. */
export const CLIENT_AT_HOME = {
  start: '注册、充值后下载 Windows 客户端，登录账号就能对话，不用创建密钥；也可以在终端里用 Claude Code',
  pet: '注册、充值、装好客户端，登录就能用了。',
}

/** Under the buttons, for somebody who is signed in. */
export const ClientNext = () => (
  <p className="prelaunch">
    已登录。<a href="#client">安装 Windows 客户端</a>，或者<a href={consolePaths.keys}>创建 API 密钥</a>在终端里用
  </p>
)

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
      <p>打开客户端，点「Log in」，在浏览器中登录，就能开始对话。</p>
    </li>
  </>
)

/** The second way, below the steps. */
export const TerminalWay = () => (
  <p className="note">
    用终端里的 Claude Code，或者用 Mac / Linux？<a href={consolePaths.keys}>创建一把 API 密钥</a>，再按<a href="/docs.html#claude">文档</a>填好就行。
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
