import { api } from './api.ts'

// The signed-in user's own API keys, through the same endpoints as the console's
// key page. sub2api returns the full key, so callers must never display or log it.
export interface ApiKey {
  id: number
  key: string
  name: string
  status: string
  expires_at: string | null
  group?: { id: number; name: string; platform: string } | null
}

export interface KeyGroup {
  id: number
  name: string
  platform: string
}

/** Keys that can be used right now: active, not expired, and bound to a group. */
export async function loadKeys(token: string): Promise<ApiKey[]> {
  const page = await api<{ items: ApiKey[] | null }>('/keys?page=1&page_size=100&status=active', { token })
  return (page.items ?? []).filter(
    (key) => key.status === 'active' && key.group && (!key.expires_at || Date.parse(key.expires_at) > Date.now()),
  )
}

/** Groups the user may bind a new key to. */
export const loadKeyGroups = async (token: string) => (await api<KeyGroup[] | null>('/groups/available', { token })) ?? []

/** A deployment may require the Idempotency-Key header (idempotency.observe_only = false). */
export const createKey = (token: string, name: string, groupId: number) =>
  api<ApiKey>('/keys', {
    token,
    method: 'POST',
    headers: { 'Idempotency-Key': crypto.randomUUID() },
    body: { name, group_id: groupId },
  })
