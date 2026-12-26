import { useEffect, useState } from 'react'
import { checksumsHref, formatBytes, formatMiB, loadRelease, type ClientRelease } from '../lib/client.ts'
import { consolePaths } from '../lib/links.ts'
import { useLinkedSection } from '../motion.ts'

const TEXT = {
  zh: {
    title: 'Windows 客户端',
    connect: ['装好后点「在浏览器中登录」，用网站账号登录就能用，不用复制密钥。也可以在网站控制台', '创建 API 密钥', '，粘贴到客户端里。不要把密钥发给任何人，Fluxgate 不会向你索要密钥。'],
    download: '下载 Windows 客户端',
    about: '适用于 64 位 Windows 10 和 11。客户端内置 Claude Code，所以同样可以使用 Fluxgate。',
    install: '怎么安装',
    steps: [
      '下载后双击安装包。浏览器如果提示「通常不会下载」，点文件旁边的「…」，选「保留」。',
      '如果弹出蓝色窗口「Windows 已保护你的电脑」，点「更多信息」，再点「仍要运行」。',
      '按提示装好后打开客户端，点「在浏览器中登录」，在网页上点允许，就能开始对话。',
    ],
    warning: { title: 'Windows 已保护你的电脑', more: '更多信息', stop: '不运行', run: '仍要运行', first: '先点「更多信息」', then: '再点「仍要运行」', note: '示意图' },
    unsigned: '出现蓝色窗口，是因为安装包还没有代码签名，Windows 会显示「未知发布者」。请只从本站下载，并核对 SHA-256 与这里显示的一致。',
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
    about: 'For 64-bit Windows 10 and 11. The client has Claude Code built in, so it works with Fluxgate too.',
    install: 'How to install',
    steps: [
      'Double-click the installer you downloaded. If the browser says it is not commonly downloaded, open the "…" menu next to the file and choose "Keep".',
      'If a blue window says "Windows protected your PC", click "More info", then "Run anyway".',
      'Follow the installer, open the client, choose to sign in with the browser and allow it on the page. You can start chatting.',
    ],
    warning: { title: 'Windows protected your PC', more: 'More info', stop: "Don't run", run: 'Run anyway', first: 'First "More info"', then: 'Then "Run anyway"', note: 'Illustration' },
    unsigned: 'The blue window appears because the installer is not code-signed yet, so Windows shows an unknown publisher. Get it from this site only, and check that its SHA-256 matches the one shown here.',
    checksums: 'Checksum file SHA256SUMS.txt',
    version: 'Version',
    date: 'Released',
    size: 'Size',
    bytes: (size: number) => `${formatBytes(size)} bytes, about ${formatMiB(size)}`,
  },
} as const

export const clientTitle = (language: keyof typeof TEXT) => TEXT[language].title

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

// The values come from a file on the server: show them as JSX text only, never through innerHTML.
export function ClientDownload({ release, language = 'zh', id, className }: { release: ClientRelease; language?: keyof typeof TEXT; id: string; className?: string }) {
  const text = TEXT[language]
  const [before, link, after] = text.connect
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
          <a className="button primary" href={release.href}>
            {text.download}
          </a>
          <a href={checksumsHref}>{text.checksums}</a>
        </div>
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
      </div>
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
      <p className="note">{text.unsigned}</p>
    </section>
  )
}

/** The button in the first screen of the home page. */
export function ClientButton() {
  return (
    useClientRelease() && (
      <a className="button" href="#client">
        下载 Windows 版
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

/** The end of a sentence about using a key. */
export const ClientClause = () => useClientRelease() && '；也可以下载我们的客户端，登录账号就能聊'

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
