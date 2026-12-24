import { useEffect, useState } from 'react'
import { checksumsHref, formatBytes, formatMiB, loadRelease, type ClientRelease } from '../lib/client.ts'
import { consolePaths } from '../lib/links.ts'

const TEXT = {
  zh: {
    title: 'Windows 客户端',
    connect: ['在网站控制台', '创建 API 密钥', '，把你自己的密钥粘贴到客户端里即可使用。不要把密钥发给任何人，Fluxgate 不会向你索要密钥。'],
    download: '下载 Windows 客户端',
    checksums: '校验文件 SHA256SUMS.txt',
    version: '版本',
    date: '发布日期',
    size: '大小',
    bytes: (size: number) => `${formatBytes(size)} 字节，约 ${formatMiB(size)}`,
  },
  en: {
    title: 'Windows client',
    connect: ['', 'Create an API key', ' in the website console, then paste your own key into the client. Do not send your key to anyone. Fluxgate will never ask you for it.'],
    download: 'Download the Windows client',
    checksums: 'Checksum file SHA256SUMS.txt',
    version: 'Version',
    date: 'Released',
    size: 'Size',
    bytes: (size: number) => `${formatBytes(size)} bytes, about ${formatMiB(size)}`,
  },
} as const

export const clientTitle = (language: keyof typeof TEXT) => TEXT[language].title

/** The published client; `null` while loading and when there is none, so callers show nothing. */
export function useClientRelease() {
  const [release, setRelease] = useState<ClientRelease | null>(null)
  useEffect(() => {
    void loadRelease().then(setRelease)
  }, [])
  return release
}

// The values come from a file on the server: show them as JSX text only, never through innerHTML.
export function ClientDownload({ release, language = 'zh', id, className }: { release: ClientRelease; language?: keyof typeof TEXT; id: string; className?: string }) {
  const text = TEXT[language]
  const [before, link, after] = text.connect
  return (
    <section className={className} id={id}>
      <h2>{text.title}</h2>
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
    </section>
  )
}
