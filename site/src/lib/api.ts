// Minimal client for the sub2api JSON envelope: { code: 0, message, data }.
export class ApiError extends Error {
  readonly status: number
  constructor(status: number, message: string) {
    super(message)
    this.name = 'ApiError'
    this.status = status
  }
}

interface Envelope<T> {
  code: number
  message?: string
  data?: T
}

export interface RequestOptions {
  token?: string | null
  method?: 'GET' | 'POST'
  body?: unknown
  signal?: AbortSignal
  headers?: Record<string, string>
}

export async function api<T>(path: string, options: RequestOptions = {}): Promise<T> {
  const headers: Record<string, string> = { Accept: 'application/json', ...options.headers }
  if (options.token) headers.Authorization = `Bearer ${options.token}`
  if (options.body !== undefined) headers['Content-Type'] = 'application/json'

  let response: Response
  try {
    response = await fetch(`/api/v1${path}`, {
      method: options.method ?? 'GET',
      headers,
      body: options.body === undefined ? undefined : JSON.stringify(options.body),
      signal: options.signal,
    })
  } catch (error) {
    if (error instanceof DOMException && error.name === 'AbortError') throw error
    throw new ApiError(0, '网络连接失败')
  }

  const payload = (await response.json().catch(() => null)) as Envelope<T> | null
  if (!response.ok) throw new ApiError(response.status, payload?.message || `HTTP ${response.status}`)
  if (!payload || payload.code !== 0 || payload.data === undefined) {
    throw new ApiError(response.status, payload?.message || '接口返回的内容无法识别')
  }
  return payload.data
}
