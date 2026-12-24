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
  ['控制台', consolePaths.dashboard],
] as const

const isCurrent = (href: string) =>
  location.pathname === href || (href === pages.home && location.pathname === '/home.html')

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
          <a className="button accent small" href={consolePaths.register}>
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
          {[...name][0]?.toUpperCase()}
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
  const [scrolled, setScrolled] = useState(false)
  useEffect(() => {
    const update = () => setScrolled(window.scrollY > 8)
    update()
    window.addEventListener('scroll', update, { passive: true })
    return () => window.removeEventListener('scroll', update)
  }, [])
  return (
    <header className={scrolled ? 'siteHeader scrolled' : 'siteHeader'}>
      <div className="headerInner">
        <a className="brand" href={pages.home}>
          <img src="/brand/logo.svg?v=3" alt="" />
          Fluxgate
        </a>
        <nav id="site-nav" className={open ? 'open' : undefined} aria-label="主导航">
          {NAV.map(([label, href]) => (
            <a key={href} href={href} aria-current={isCurrent(href) ? 'page' : undefined}>
              {label}
            </a>
          ))}
        </nav>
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
