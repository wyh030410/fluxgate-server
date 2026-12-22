import { api, ApiError } from './api.ts'

// The sub2api console owns the login session and keeps it in localStorage on
// this origin. The site reads it, confirms it with /auth/me, and renews it the
// same way the console does (src/sub2api/frontend/src/api/tokenRefresh.ts).
const TOKEN = 'auth_token'
const USER = 'auth_user'
const REFRESH = 'refresh_token'
const EXPIRES = 'token_expires_at'
const REFRESH_LOCK = 'sub2api-auth-token-refresh'
// The console waits for the same lock, so a stalled request must not hold it forever.
const REFRESH_TIMEOUT = 30_000

export interface User {
  id: number
  email: string
  username: string
  balance: number
}

export interface Session {
  user: User
  token: string
}

interface TokenPair {
  access_token: string
  refresh_token: string
  expires_in: number
}

const isUnauthorized = (error: unknown) => error instanceof ApiError && error.status === 401

/** Returns a usable access token after `failed` was rejected, or null if the session is over. */
async function renew(failed: string): Promise<string | null> {
  const run = async () => {
    // Refresh tokens are single use: if the console renewed first, take its result.
    const current = localStorage.getItem(TOKEN)
    if (current && current !== failed) return current
    const refreshToken = localStorage.getItem(REFRESH)
    if (!refreshToken) return null
    try {
      const pair = await api<TokenPair>('/auth/refresh', {
        method: 'POST',
        body: { refresh_token: refreshToken },
        signal: AbortSignal.timeout(REFRESH_TIMEOUT),
      })
      // The user may have logged out or switched accounts while this was in flight.
      if (localStorage.getItem(REFRESH) !== refreshToken) return localStorage.getItem(TOKEN)
      localStorage.setItem(TOKEN, pair.access_token)
      localStorage.setItem(EXPIRES, String(Date.now() + pair.expires_in * 1000))
      localStorage.setItem(REFRESH, pair.refresh_token)
      return pair.access_token
    } catch (error) {
      if (error instanceof ApiError && error.status >= 400 && error.status < 500) return null
      throw error
    }
  }
  return navigator.locks ? navigator.locks.request(REFRESH_LOCK, run) : run()
}

/** The confirmed session, or null for a guest. Throws only when the server cannot be reached. */
export async function loadSession(): Promise<Session | null> {
  const token = localStorage.getItem(TOKEN)
  if (!token) return null
  try {
    return { user: await api<User>('/auth/me', { token }), token }
  } catch (error) {
    if (!isUnauthorized(error)) throw error
  }
  const renewed = await renew(token)
  if (!renewed) return null
  try {
    return { user: await api<User>('/auth/me', { token: renewed }), token: renewed }
  } catch (error) {
    if (isUnauthorized(error)) return null
    throw error
  }
}

export async function logout(): Promise<void> {
  const refreshToken = localStorage.getItem(REFRESH)
  try {
    await api('/auth/logout', { method: 'POST', body: { refresh_token: refreshToken ?? '' } })
  } catch {
    // Signing out locally must work even when the server cannot be reached.
  }
  for (const key of [TOKEN, USER, REFRESH, EXPIRES]) localStorage.removeItem(key)
}
