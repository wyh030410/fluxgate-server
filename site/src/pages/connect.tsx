import { useState } from 'react'
import { TopUp } from '../components/TopUp.tsx'
import { logout } from '../lib/auth.ts'
import { clientKey, forgetRequest, handOver, inEnglish, isOpen, returnHere, takeRequest } from '../lib/clientLogin.ts'
import { consolePaths } from '../lib/links.ts'
import { formatUsd } from '../lib/plaza.ts'
import { mount } from '../mount.tsx'
import { useSite } from '../session.tsx'

const TEXT = {
  zh: {
    done: '登录成功',
    doneNote: '请回到 Fluxgate 客户端。这个网页可以关掉。',
    failed: '登录没有完成',
    failedNote: '回到 Fluxgate 客户端，重新点一次登录。',
    direct: '请从客户端打开这个页面',
    directNote: '回到 Fluxgate 客户端，重新点一次登录。',
    loading: '正在读取登录状态…',
    signIn: '登录 Fluxgate 客户端',
    signInNote: '先登录你的账号，登录后会自动回到这里。',
    login: '登录',
    register: '注册新账号',
    ask: '允许客户端使用这个账号？',
    account: '账号',
    balance: '余额',
    askNote: '允许后，这台电脑上的客户端会用你账号里的余额。只在你自己刚点了登录时允许。',
    empty: '余额是 0，充值到账后就能对话。',
    topUp: '去充值',
    problem: '没有完成：',
    unknown: '未知错误',
    allow: '允许',
    busy: '正在连接…',
    busyNote: '如果网页打不开，请回到客户端重新点一次登录。',
    change: '换一个账号',
  },
  en: {
    done: 'You are signed in',
    doneNote: 'Go back to the Fluxgate app. You can close this page.',
    failed: 'Signing in was not completed',
    failedNote: 'Go back to the Fluxgate app and sign in again.',
    direct: 'Open this page from the app',
    directNote: 'Go back to the Fluxgate app and sign in again.',
    loading: 'Checking whether you are signed in…',
    signIn: 'Sign in to the Fluxgate app',
    signInNote: 'Sign in to your account first. You then return here by yourself.',
    login: 'Sign in',
    register: 'Create an account',
    ask: 'Let the app use this account?',
    account: 'Account',
    balance: 'Balance',
    askNote: 'The app on this computer will use the balance of your account. Allow this only if you have just started signing in yourself.',
    empty: 'Your balance is 0. You can chat once your top-up has arrived.',
    topUp: 'Top up',
    problem: 'Not completed: ',
    unknown: 'unknown error',
    allow: 'Allow',
    busy: 'Connecting…',
    busyNote: 'If the next page does not open, go back to the app and sign in again.',
    change: 'Use another account',
  },
}

// The client sends the browser back here with #done or #failed.
const ENDED = location.hash === '#done' || location.hash === '#failed' ? location.hash : null
if (ENDED) forgetRequest()
const request = ENDED ? null : takeRequest()
const english = inEnglish()
const t = TEXT[english ? 'en' : 'zh']
if (english) document.documentElement.lang = 'en'

// An address pasted into this tab changes only what is behind the "#", and "back" can show this page as it was left.
addEventListener('hashchange', () => location.reload())
addEventListener('pageshow', (event) => {
  if (event.persisted) location.reload()
})

const Message = ({ title, note }: { title: string; note: string }) => (
  <>
    <h1>{title}</h1>
    <p>{note}</p>
  </>
)

const Empty = ({ primary = false }: { primary?: boolean }) => (
  <>
    <p className="connectNote">{t.empty}</p>
    <TopUp label={t.topUp} language={english ? 'en' : 'zh'} className={primary ? 'button primary' : 'button small'} />
  </>
)

function Connect() {
  const { session, settings } = useSite()
  const [busy, setBusy] = useState(false)
  const [expired, setExpired] = useState(false)
  const [error, setError] = useState('')

  if (ENDED === '#done') {
    return (
      <>
        <Message title={t.done} note={t.doneNote} />
        {session && session.user.balance <= 0 && <Empty primary />}
      </>
    )
  }
  if (ENDED || expired) return <Message title={t.failed} note={t.failedNote} />
  if (!request) return <Message title={t.direct} note={t.directNote} />
  if (session === undefined) return <p role="status">{t.loading}</p>
  if (!session) {
    return (
      <>
        <Message title={t.signIn} note={t.signInNote} />
        <div className="connectActions">
          <a className="button primary" href={consolePaths.login} onClick={returnHere}>{t.login}</a>
          {settings?.registration_enabled !== false && <a className="button" href={consolePaths.register} onClick={returnHere}>{t.register}</a>}
        </div>
      </>
    )
  }

  const { user } = session
  const allow = async () => {
    // Nobody waits for the key any more: do not read or create one.
    if (!isOpen(request)) return setExpired(true)
    setBusy(true)
    setError('')
    try {
      const target = await handOver(request, await clientKey(session.token), user.id)
      forgetRequest()
      // Not replace(): when the client has given up meanwhile, "back" leads from the browser's error to this page.
      location.assign(target)
    } catch (reason) {
      setBusy(false)
      setError(reason instanceof Error ? reason.message : t.unknown)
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
      <h1>{t.ask}</h1>
      <dl className="connectAccount">
        <div><dt>{t.account}</dt><dd>{user.email}</dd></div>
        <div><dt>{t.balance}</dt><dd>{formatUsd(Math.floor(user.balance * 100) / 100)}</dd></div>
      </dl>
      {user.balance <= 0 && <Empty />}
      <p>{t.askNote}</p>
      {error && <p role="alert">{t.problem}{error}</p>}
      <div className="connectActions">
        <button type="button" className="button primary" disabled={busy} onClick={() => void allow()}>{busy ? t.busy : t.allow}</button>
        <button type="button" className="button" disabled={busy} onClick={() => void change()}>{t.change}</button>
      </div>
      {busy && <p role="status">{t.busyNote}</p>}
    </>
  )
}

mount(
  <main className="page connect">
    <Connect />
  </main>,
)
