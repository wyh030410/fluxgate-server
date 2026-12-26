import { api } from './api.ts'

// Signing in to the desktop client with the account of this browser. The client opens
// /connect.html#p=<port>&k=<public key>&s=<state>&x=<expiry>, with &l=en for English (fluxgate_agent docs/LOGIN-FLOW.md). After the user
// allows it, their key is encrypted for that public key and handed to the client at
// 127.0.0.1:<port>: the address the browser opens, and its history, hold ciphertext only.
export interface ClientRequest {
  port: number
  publicKey: string
  state: string
  /** When the client stops waiting, in milliseconds. */
  expires: number
  english: boolean
}

const REQUEST = 'fg-client-login'
/** Set while the user is away to sign in; our script in the sub2api pages then returns here. */
const RETURN = 'fg-client-login-return'
/** Kept longer than the request: the page also shows how it ended. */
const ENGLISH = 'fg-client-login-en'
const LIFETIME = 10 * 60_000
const INFO = 'fluxgate-login-1'
const KEY_NAME = 'Fluxgate Agent'

export function parseRequest(hash: string): ClientRequest | null {
  const values = new URLSearchParams(hash.replace(/^#/, ''))
  const [port, publicKey, state, until] = [Number(values.get('p')), values.get('k') ?? '', values.get('s') ?? '', Number(values.get('x')) * 1000]
  // 65 and 16 bytes in base64url.
  return Number.isInteger(port) && port >= 1024 && port <= 65535 && /^[\w-]{87}$/.test(publicKey) && /^[\w-]{22}$/.test(state) && until > 0
    ? { port, publicKey, state, expires: Math.min(until, Date.now() + LIFETIME), english: values.get('l') === 'en' }
    : null
}

/** The request in the address, or the one kept in this tab while the user signed in. */
export function takeRequest(): ClientRequest | null {
  sessionStorage.removeItem(RETURN)
  const fresh = parseRequest(location.hash)
  if (fresh) {
    sessionStorage.setItem(REQUEST, JSON.stringify(fresh))
    sessionStorage.setItem(ENGLISH, fresh.english ? '1' : '')
    history.replaceState(null, '', location.pathname)
    return isOpen(fresh) ? fresh : null
  }
  try {
    const kept = JSON.parse(sessionStorage.getItem(REQUEST) ?? 'null') as ClientRequest | null
    return kept && isOpen(kept) ? kept : null
  } catch {
    return null
  }
}
export const isOpen = (request: ClientRequest) => Date.now() < request.expires
export const inEnglish = () => sessionStorage.getItem(ENGLISH) === '1'
export const returnHere = () => sessionStorage.setItem(RETURN, String(Date.now()))
export const forgetRequest = () => sessionStorage.removeItem(REQUEST)

interface OwnKey {
  key: string
  name: string
  status: string
  expires_at: string | null
  quota: number
  quota_used: number
  ip_whitelist: string[] | null
  ip_blacklist: string[] | null
  group?: Group | null
}
interface Group {
  id: number
  platform: string
  status?: string
  subscription_type?: string
}

/** A key keeps its group when the user may no longer use it (closed, or a subscription that ended): then it is of no use. */
const usable = (key: OwnKey, groups: Group[]) =>
  key.name === KEY_NAME && key.status === 'active' && groups.some(({ id }) => id === key.group?.id) &&
  (!key.expires_at || Date.parse(key.expires_at) > Date.now()) && (!key.quota || key.quota_used < key.quota) &&
  !key.ip_whitelist?.length && !key.ip_blacklist?.length

/** The user's key for the client: the one it already has, or a new one in the group with the Claude models. */
export async function clientKey(token: string): Promise<string> {
  const groups = ((await api<Group[] | null>('/groups/available', { token, cache: 'no-store' })) ?? [])
    .filter((group) => group.platform === 'anthropic' && (group.status ?? 'active') === 'active')
  const page = await api<{ items: OwnKey[] | null }>('/keys?page=1&page_size=100&status=active', { token, cache: 'no-store' })
  const known = (page.items ?? []).find((key) => usable(key, groups))
  if (known) return known.key
  const group = groups.find((entry) => entry.subscription_type !== 'subscription') ?? groups[0]
  if (!group) throw new Error(inEnglish() ? 'Your account has no group with the Claude models yet' : '你的账号还没有可用的 Claude 分组，请联系开发者')
  return (await api<OwnKey>('/keys', { token, method: 'POST', body: { name: KEY_NAME, group_id: group.id }, cache: 'no-store' })).key
}

const toBytes = (text: string) => Uint8Array.from(atob(text.replaceAll('-', '+').replaceAll('_', '/')), (c) => c.charCodeAt(0))
const toText = (bytes: Uint8Array) => btoa(String.fromCharCode(...bytes)).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '')

/** The address that hands `key` to the waiting client. Only that client can read what is in it. */
export async function handOver({ port, publicKey, state }: ClientRequest, key: string, user: number): Promise<string> {
  const { subtle } = crypto
  const curve = { name: 'ECDH', namedCurve: 'P-256' }
  const salt = toBytes(state)
  const theirs = await subtle.importKey('raw', toBytes(publicKey), curve, false, [])
  const mine = await subtle.generateKey(curve, false, ['deriveBits'])
  const shared = await subtle.importKey('raw', await subtle.deriveBits({ name: 'ECDH', public: theirs }, mine.privateKey, 256), 'HKDF', false, ['deriveKey'])
  const secret = await subtle.deriveKey(
    { name: 'HKDF', hash: 'SHA-256', salt, info: new TextEncoder().encode(INFO) }, shared, { name: 'AES-GCM', length: 256 }, false, ['encrypt'],
  )
  const iv = crypto.getRandomValues(new Uint8Array(12))
  const sealed = await subtle.encrypt({ name: 'AES-GCM', iv, additionalData: salt }, secret, new TextEncoder().encode(JSON.stringify({ key, user })))
  const sender = toText(new Uint8Array(await subtle.exportKey('raw', mine.publicKey)))
  return `http://127.0.0.1:${port}/login?s=${state}&e=${sender}&d=${toText(new Uint8Array([...iv, ...new Uint8Array(sealed)]))}`
}
