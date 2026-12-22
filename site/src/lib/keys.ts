import { api, ApiError } from './api.ts'
import { loadSession } from './auth.ts'

// The signed-in user's own API keys, through the endpoints of the console's key
// page. sub2api puts the full key in the list as well, so loadKeys() copies the
// fields it needs and lets the response go: only loadKeySecret() returns a key.
// Both responses contain keys, so neither may enter the browser's HTTP cache.

/** A key the user can choose. Never holds the key itself. */
export interface KeyChoice {
  id: number
  name: string
  group: string
}

interface ListedKey {
  id: number
  name: string
  status: string
  expires_at: string | null
  group?: { name: string } | null
}

/** Keys that can be used right now: active, not expired, and bound to a group. */
export async function loadKeys(token: string): Promise<KeyChoice[]> {
  const page = await api<{ items: ListedKey[] | null }>('/keys?page=1&page_size=100&status=active', { token, cache: 'no-store' })
  return (page.items ?? []).flatMap(({ id, name, status, expires_at, group }) =>
    status === 'active' && group && (!expires_at || Date.parse(expires_at) > Date.now()) ? [{ id, name, group: group.name }] : [],
  )
}

/**
 * The full text of one key. The page may have been open for hours, so this
 * confirms the session first; loadSession() renews it under the console's lock.
 */
export async function loadKeySecret(id: number, signal?: AbortSignal): Promise<string> {
  const session = await loadSession()
  if (!session) throw new ApiError(401, '登录已过期，请重新登录')
  return (await api<{ key: string }>(`/keys/${id}`, { token: session.token, signal, cache: 'no-store' })).key
}
