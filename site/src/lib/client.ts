// The Windows client offered on the site, described by /client/latest.json. The file does not exist
// until a client is published, and anything that does not match the rules below counts as missing.
const MANIFEST = '/client/latest.json'
const MAX_BODY = 4096
const MAX_SIZE = 4 * 1024 ** 3

export const checksumsHref = '/client/SHA256SUMS.txt'

export interface ClientRelease {
  version: string
  sha256: string
  size: number
  date: string
  /** Built from the checked file name; an address in the manifest is never used. */
  href: string
}

function isDate(value: string): boolean {
  if (!/^[0-9]{4}-[0-9]{2}-[0-9]{2}$/.test(value)) return false
  const time = Date.parse(`${value}T00:00:00Z`)
  return !Number.isNaN(time) && new Date(time).toISOString().startsWith(value)
}

/** The release a manifest describes, or `null` when any field is missing or wrong. Other fields are ignored. */
export function parseRelease(manifest: unknown): ClientRelease | null {
  if (typeof manifest !== 'object' || manifest === null) return null
  const { version, file, sha256, size, date } = manifest as Record<string, unknown>
  if (typeof version !== 'string' || !/^[0-9]{1,4}(\.[0-9]{1,4}){2}$/.test(version)) return null
  // A pattern, so that the built files contain no installer name: tools/deploy-check/download-check.sh looks for one.
  if (typeof file !== 'string' || /^Fluxgate-Setup-([0-9.]+)-x64\.exe$/.exec(file)?.[1] !== version) return null
  if (typeof sha256 !== 'string' || !/^[0-9a-f]{64}$/.test(sha256)) return null
  if (typeof size !== 'number' || !Number.isSafeInteger(size) || size <= 0 || size > MAX_SIZE) return null
  if (typeof date !== 'string' || !isDate(date)) return null
  return { version, sha256, size, date, href: `/client/${file}` }
}

/** The body as text, or `null` as soon as it is longer than MAX_BODY bytes. */
async function readSmall(response: Response): Promise<string | null> {
  const reader = response.body?.getReader()
  if (!reader) return null
  const decoder = new TextDecoder('utf-8', { fatal: true })
  let text = ''
  let length = 0
  for (;;) {
    const { done, value } = await reader.read()
    if (done) return text + decoder.decode()
    length += value.byteLength
    if (length > MAX_BODY) {
      await reader.cancel()
      return null
    }
    text += decoder.decode(value, { stream: true })
  }
}

/** The published client, or `null` when there is none or its manifest cannot be trusted. Never throws. */
export async function loadRelease(): Promise<ClientRelease | null> {
  try {
    // `same-origin` makes a redirect to another host fail instead of being followed.
    const response = await fetch(MANIFEST, { mode: 'same-origin', cache: 'no-store', credentials: 'omit' })
    const type = response.headers.get('content-type')?.split(';')[0]!.trim().toLowerCase()
    if (!response.ok || type !== 'application/json' || new URL(response.url).origin !== location.origin) {
      await response.body?.cancel()
      return null
    }
    const text = await readSmall(response)
    return text === null ? null : parseRelease(JSON.parse(text))
  } catch {
    return null
  }
}

/** Phones and tablets cannot run the installer. An iPad calls itself a Mac, but no Mac has a touch screen. */
export const isHandheld = (agent: string, touchPoints: number) => /Mobi|Android|OpenHarmony/i.test(agent) || (/Macintosh/.test(agent) && touchPoints > 1)

/** Computers without Windows get the guide for the terminal first. */
export const isOtherComputer = (agent: string) => /Macintosh|X11|Linux/.test(agent)
export const isEdge = (agent: string) => /\bEdg\//.test(agent)

const count = new Intl.NumberFormat('en-US')
export const formatBytes = (size: number) => count.format(size)
export const formatMB = (size: number) => `${Math.round(size / 1024 ** 2)} MB`
