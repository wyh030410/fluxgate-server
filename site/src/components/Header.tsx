import { useEffect, useRef, useState } from 'react'
import { logout } from '../lib/auth.ts'
import { consolePaths, pages } from '../lib/links.ts'
import { formatUsd } from '../lib/plaza.ts'
import { useSite } from '../session.tsx'
import { TopUp } from './TopUp.tsx'

const NAV = [
  ['首页', pages.home],
  ['模型广场', pages.models],
  ['文档', pages.docs],
  ['操练场', pages.playground],
  ['控制台', consolePaths.dashboard],
] as const

const isCurrent = (href: string) =>
  location.pathname === href || (href === pages.home && location.pathname === '/home.html')

function ThemeButton() {
  const [light, setLight] = useState(document.documentElement.dataset.theme === 'light')
  const toggle = () => {
    const theme = light ? 'dark' : 'light'
    document.documentElement.dataset.theme = theme
    // Same key as the sub2api console, so both follow one choice.
    try {
      localStorage.setItem('theme', theme)
    } catch {
      // Storage may be blocked; the switch still applies to this page.
    }
    setLight(!light)
  }
  return (
    <button type="button" className="iconButton" onClick={toggle} aria-label={light ? '切换到深色' : '切换到浅色'}>
      <svg viewBox="0 0 24 24" aria-hidden="true">
        {light ? (
          <path d="M20 14.5A8.5 8.5 0 0 1 9.5 4 8.5 8.5 0 1 0 20 14.5Z" />
        ) : (
          <path d="M12 8a4 4 0 1 0 0 8 4 4 0 0 0 0-8ZM12 2v2M12 20v2M2 12h2M20 12h2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4" />
        )}
      </svg>
    </button>
  )
}

function Account() {
  const { session, settings } = useSite()
  const menu = useRef<HTMLDetailsElement>(null)

  useEffect(() => {
    const close = (event: Event) => {
      if (!menu.current?.open) return
      if (event instanceof KeyboardEvent) {
        if (event.key !== 'Escape') return
        menu.current.querySelector('summary')?.focus()
      } else if (menu.current.contains(event.target as Node)) return
      menu.current.open = false
    }
    document.addEventListener('click', close)
    document.addEventListener('keydown', close)
    return () => {
      document.removeEventListener('click', close)
      document.removeEventListener('keydown', close)
    }
  }, [])

  if (session === undefined) return <span className="account" aria-hidden="true" />
  if (!session) {
    return (
      <span className="account">
        <a href={consolePaths.login}>登录</a>
        {settings?.registration_enabled !== false && (
          <a className="button small" href={consolePaths.register}>
            注册
          </a>
        )}
      </span>
    )
  }

  const { user } = session
  const name = user.username || user.email
  return (
    <details className="account menu" ref={menu}>
      <summary aria-label={`账号菜单：${name}`}>
        <span className="avatar" aria-hidden="true">
          {user.avatar_url ? <img src={user.avatar_url} alt="" /> : [...name][0]?.toUpperCase()}
        </span>
        <span className="accountName">{name}</span>
      </summary>
      <div className="menuPanel">
        <p>
          余额 <b>{formatUsd(Math.round(user.balance * 100) / 100)}</b>
        </p>
        <a href={consolePaths.dashboard}>控制台</a>
        <a href={consolePaths.keys}>API 密钥</a>
        <a href={consolePaths.usage}>使用记录</a>
        <TopUp />
        <a href={consolePaths.profile}>个人资料</a>
        <button type="button" onClick={() => void logout().then(() => location.reload())}>
          退出登录
        </button>
      </div>
    </details>
  )
}

export function Header() {
  const [open, setOpen] = useState(false)
  return (
    <header className="siteHeader">
      <div className="headerInner">
        <a className="brand" href={pages.home}>
          <img src="/brand/logo.svg?v=2" alt="" />
          Fluxgate
        </a>
        <nav id="site-nav" className={open ? 'open' : undefined} aria-label="主导航">
          {NAV.map(([label, href]) => (
            <a key={href} href={href} aria-current={isCurrent(href) ? 'page' : undefined}>
              {label}
            </a>
          ))}
        </nav>
        <ThemeButton />
        <Account />
        <button
          type="button"
          className="iconButton navToggle"
          aria-label="导航菜单"
          aria-expanded={open}
          aria-controls="site-nav"
          onClick={() => setOpen(!open)}
        >
          <svg viewBox="0 0 24 24" aria-hidden="true">
            <path d={open ? 'M6 6l12 12M18 6L6 18' : 'M4 7h16M4 12h16M4 17h16'} />
          </svg>
        </button>
      </div>
    </header>
  )
}
