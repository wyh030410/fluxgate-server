import { useState } from 'react'
import { CONTACT } from '../components/TopUp.tsx'
import { logout } from '../lib/auth.ts'
import { clientKey, forgetRequest, handOver, returnHere, takeRequest } from '../lib/clientLogin.ts'
import { consolePaths } from '../lib/links.ts'
import { formatUsd } from '../lib/plaza.ts'
import { mount } from '../mount.tsx'
import { useSite } from '../session.tsx'

// The client sends the browser back here with #done or #failed.
const ENDED = location.hash === '#done' || location.hash === '#failed' ? location.hash : null
if (ENDED) forgetRequest()
const request = ENDED ? null : takeRequest()

function Connect() {
  const { session, settings } = useSite()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')

  if (ENDED === '#done') {
    return (
      <>
        <h1>登录成功</h1>
        <p>回到 Fluxgate 客户端就可以开始用了，这个网页可以关掉。</p>
      </>
    )
  }
  if (ENDED || !request) {
    return (
      <>
        <h1>{ENDED ? '登录没有完成' : '请从客户端打开这个页面'}</h1>
        <p>回到 Fluxgate 客户端，点「在浏览器中登录」{ENDED && '再试一次'}。</p>
      </>
    )
  }
  if (session === undefined) return <p role="status">正在读取登录状态…</p>
  if (!session) {
    return (
      <>
        <h1>登录 Fluxgate 客户端</h1>
        <p>先登录你的账号，登录后会自动回到这里。</p>
        <div className="connectActions">
          <a className="button primary" href={consolePaths.login} onClick={returnHere}>登录</a>
          {settings?.registration_enabled !== false && <a className="button" href={consolePaths.register} onClick={returnHere}>注册新账号</a>}
        </div>
      </>
    )
  }

  const { user } = session
  const allow = async () => {
    setBusy(true)
    setError('')
    try {
      const target = await handOver(request, await clientKey(session.token), user.id)
      forgetRequest()
      location.replace(target)
    } catch (reason) {
      setBusy(false)
      setError(reason instanceof Error ? reason.message : '未知错误')
    }
  }
  const change = async () => {
    setBusy(true)
    await logout()
    returnHere()
    location.assign(consolePaths.login)
  }
  return (
    <>
      <h1>允许客户端使用这个账号？</h1>
      <dl className="connectAccount">
        <div><dt>账号</dt><dd>{user.email}</dd></div>
        <div><dt>余额</dt><dd>{formatUsd(Math.floor(user.balance * 100) / 100)}</dd></div>
      </dl>
      <p>允许后，这台电脑上的 Fluxgate 客户端会使用你账号里的余额。只在你自己刚点了「在浏览器中登录」时允许。</p>
      {user.balance <= 0 && <p className="connectNote">现在余额是 0，登录后还不能对话。充值{CONTACT}</p>}
      {error && <p role="alert">没有完成：{error}</p>}
      <div className="connectActions">
        <button type="button" className="button primary" disabled={busy} onClick={() => void allow()}>{busy ? '正在连接…' : '允许'}</button>
        <button type="button" className="button" disabled={busy} onClick={() => void change()}>换一个账号</button>
      </div>
    </>
  )
}

mount(
  <main className="page connect">
    <Connect />
  </main>,
)
