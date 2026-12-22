import { StrictMode, useEffect, useState, type MouseEvent } from 'react'
import { createRoot } from 'react-dom/client'
import { api, ApiError } from '../lib/api.ts'
import type { User } from '../lib/auth.ts'
import { ConnectError, deliver, maskEmail, obtainKey, parseRequest, type ConnectRequest } from '../lib/connect.ts'
import { consolePaths } from '../lib/links.ts'
import '../style.css'

/** True only inside a page of this site; reading another origin's location throws. */
function embeddedBySite(): boolean {
  try {
    return window.top !== window.self && window.top?.location.origin === location.origin
  } catch {
    return false
  }
}

function readRequest(): ConnectRequest | ConnectError {
  const { search } = location
  // The address carries the login token: drop it before anything else runs.
  history.replaceState(null, '', location.pathname)
  if (new URLSearchParams(search).get('theme') === 'light') document.documentElement.dataset.theme = 'light'
  try {
    const request = parseRequest(search, location.origin)
    return embeddedBySite() ? request : new ConnectError('请从桌面客户端发起连接。')
  } catch (error) {
    return error instanceof ConnectError ? error : new ConnectError('连接参数不正确，请回到桌面客户端重新发起连接。')
  }
}

function explain(error: unknown): ConnectError {
  if (error instanceof ConnectError) return error
  if (error instanceof ApiError && error.status === 401) return new ConnectError('登录已过期，请刷新页面或重新登录后再试。')
  const status = error instanceof ApiError && error.status ? `（HTTP ${error.status}）` : ''
  return new ConnectError(`连接失败${status}，请稍后重试。`)
}

function Problem({ error }: { error: ConnectError }) {
  return (
    <p className="state" role="alert">
      {error.message}
      {error.keysPage && (
        <a href={consolePaths.keys} target="_top">
          打开 API 密钥页
        </a>
      )}
    </p>
  )
}

function Connect({ request }: { request: ConnectRequest }) {
  const [user, setUser] = useState<User | null>(null)
  const [error, setError] = useState<ConnectError | null>(null)
  const [state, setState] = useState<'idle' | 'working' | 'sent'>('idle')

  useEffect(() => {
    api<User>('/auth/me', { token: request.token }).then(setUser, (reason) => setError(explain(reason)))
  }, [request])

  const connect = async (event: MouseEvent) => {
    // Only a real click by the user may hand out the key.
    if (!event.nativeEvent.isTrusted || !user || state !== 'idle') return
    setError(null)
    setState('working')
    try {
      const key = await obtainKey(request.token)
      deliver(request.port, { state: request.state, key: key.key, key_id: key.id, user_id: user.id, email: user.email })
      setState('sent')
    } catch (reason) {
      setError(explain(reason))
      setState('idle')
    }
  }

  return (
    <>
      {user && (
        <>
          <p>
            把这台电脑上的 Fluxgate 桌面端连接到账号 <b>{maskEmail(user.email)}</b>。
          </p>
          <p className="muted">
            连接后，桌面端会使用你账号里名为“Fluxgate Agent”的 API 密钥，费用从账户余额扣除。如果不是你在桌面端发起的，请关闭此页。
          </p>
          <button type="button" className="button primary" disabled={state !== 'idle'} onClick={(event) => void connect(event)}>
            {state === 'idle' ? '连接桌面端' : '正在连接…'}
          </button>
          {state === 'sent' && <p className="note">如果页面没有变化，请确认桌面客户端仍在运行，然后从客户端重新发起连接。</p>}
        </>
      )}
      {!user && !error && <p role="status">正在确认账号…</p>}
      {error && <Problem error={error} />}
    </>
  )
}

const request = readRequest()

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <main className="connect">
      <h1>连接桌面端</h1>
      {request instanceof ConnectError ? <Problem error={request} /> : <Connect request={request} />}
    </main>
  </StrictMode>,
)
