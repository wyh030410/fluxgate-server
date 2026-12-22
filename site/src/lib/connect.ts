import { api } from './api.ts'
import { createKey, loadKeyGroups, type ApiKey } from './keys.ts'

// "Connect the desktop client" protocol, version 1. The sub2api console embeds
// the page in an iframe and appends the login token and its own address
// (src_url) to the URL. The desktop client put fg_v, fg_port and fg_state on
// that outer address. Neither the token nor the key may be stored, logged, put
// in a URL, or included in an error message.
export const KEY_NAME = 'Fluxgate Agent'
/** New keys are only ever created in this group. */
export const KEY_GROUP = 'fluxgate-anthropic'

export interface ConnectRequest {
  token: string
  port: number
  state: string
}

/** A problem whose message is written for the user. */
export class ConnectError extends Error {
  /** The user can fix this on the console's API key page. */
  readonly keysPage: boolean
  constructor(message: string, keysPage = false) {
    super(message)
    this.name = 'ConnectError'
    this.keysPage = keysPage
  }
}

const NOT_FROM_CLIENT = '请从桌面客户端发起连接。'

/** Reads and validates the page address. `origin` is the page's own origin. */
export function parseRequest(search: string, origin: string): ConnectRequest {
  const own = new URLSearchParams(search)
  const token = own.get('token')
  const source = own.get('src_url')
  if (!token || !source) throw new ConnectError(NOT_FROM_CLIENT)

  const outer = URL.parse(source)
  if (outer?.origin !== origin) throw new ConnectError('页面来源不正确，无法连接。')
  const { searchParams } = outer
  if (!['fg_v', 'fg_port', 'fg_state'].some((name) => searchParams.has(name))) throw new ConnectError(NOT_FROM_CLIENT)

  // A repeated parameter is ambiguous, so it counts as invalid.
  const only = (name: string) => {
    const values = searchParams.getAll(name)
    return values.length === 1 ? values[0]! : ''
  }
  if (only('fg_v') !== '1') throw new ConnectError('桌面客户端版本不受支持，请升级到最新版后重试。')
  const port = only('fg_port')
  const state = only('fg_state')
  const validPort = /^[1-9]\d{3,4}$/.test(port) && Number(port) >= 1024 && Number(port) <= 65535
  if (!validPort || !/^[A-Za-z0-9_-]{43}$/.test(state)) {
    throw new ConnectError('连接参数不正确，请回到桌面客户端重新发起连接。')
  }
  return { token, port: Number(port), state }
}

/** The user's existing key for the desktop client, or a new one. */
export async function obtainKey(token: string): Promise<ApiKey> {
  const query = new URLSearchParams({ search: KEY_NAME, page_size: '1000', sort_by: 'created_at', sort_order: 'asc' })
  const page = await api<{ items: ApiKey[] | null }>(`/keys?${query}`, { token })
  // The search is fuzzy; the list is oldest first.
  const existing = page.items?.find((key) => key.name === KEY_NAME)
  if (existing) {
    const expired = existing.expires_at != null && Date.parse(existing.expires_at) <= Date.now()
    if (existing.status !== 'active' || expired) {
      throw new ConnectError(`名为“${KEY_NAME}”的 API 密钥已停用、过期或用完额度。请在 API 密钥页启用或删除它，再重试。`, true)
    }
    return existing
  }
  const group = (await loadKeyGroups(token)).find(({ name }) => name === KEY_GROUP)
  if (!group) throw new ConnectError('你的账号没有桌面客户端所需的分组，请联系开发者。')
  return createKey(token, KEY_NAME, group.id)
}

export interface Delivery {
  state: string
  key: string
  key_id: number
  user_id: number
  email: string
}

/**
 * Hands the key to the desktop client on this computer. This is the only place
 * that sends it. The host is a literal; only the port comes from the request.
 * A top-level form POST keeps the key out of every URL and needs no CORS. If it
 * ever has to become fetch(), change this function and add
 * http://127.0.0.1:* to connect-src in the page's Content-Security-Policy.
 */
export function deliver(port: number, delivery: Delivery): void {
  const form = document.createElement('form')
  form.method = 'post'
  form.action = `http://127.0.0.1:${port}/callback`
  form.target = '_top'
  form.hidden = true
  for (const [name, value] of Object.entries({ v: 1, ...delivery })) {
    const input = document.createElement('input')
    input.type = 'hidden'
    input.name = name
    input.value = String(value)
    form.append(input)
  }
  document.body.append(form)
  form.submit()
  form.remove()
}

/** a***@example.com */
export function maskEmail(email: string): string {
  const at = email.lastIndexOf('@')
  return at < 1 ? '***' : `${[...email][0]}***${email.slice(at)}`
}
