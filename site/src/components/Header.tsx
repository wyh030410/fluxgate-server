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

const THEMES = {
  system: { label: '跟随系统', next: 'light', icon: 'M4 5h16v11H4zM9 20h6M12 16v4' },
  light: { label: '浅色', next: 'dark', icon: 'M12 8a4 4 0 1 0 0 8 4 4 0 0 0 0-8ZM12 2v2M12 20v2M2 12h2M20 12h2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4' },
  dark: { label: '深色', next: 'system', icon: 'M20 14.5A8.5 8.5 0 0 1 9.5 4 8.5 8.5 0 1 0 20 14.5Z' },
} as const
type Theme = keyof typeof THEMES

// Same key as the sub2api console, so both follow one choice. Like there, no value means the system setting.
function savedTheme(): Theme {
  try {
    const value = localStorage.getItem('theme')
    return value === 'light' || value === 'dark' ? value : 'system'
  } catch {
    return 'system'
  }
}

function ThemeButton() {
  const [theme, setTheme] = useState(savedTheme)
  useEffect(() => {
    const system = matchMedia('(prefers-color-scheme: dark)')
    const apply = () => {
      document.documentElement.dataset.theme = theme === 'system' ? (system.matches ? 'dark' : 'light') : theme
    }
    apply()
    system.addEventListener('change', apply)
    return () => system.removeEventListener('change', apply)
  }, [theme])
  useEffect(() => {
    // Changed in another tab, or in the console before coming back to this page.
    const follow = () => setTheme(savedTheme())
    window.addEventListener('storage', follow)
    window.addEventListener('pageshow', follow)
    return () => {
      window.removeEventListener('storage', follow)
      window.removeEventListener('pageshow', follow)
    }
  }, [])
  const { label, next, icon } = THEMES[theme]
  const change = () => {
    setTheme(next)
    try {
      if (next === 'system') localStorage.removeItem('theme')
      else localStorage.setItem('theme', next)
    } catch {
      // Storage may be blocked; the switch still applies to this page.
    }
  }
  const title = `外观：${label}，点击切换到${THEMES[next].label}`
  return (
    <button type="button" className="iconButton" onClick={change} aria-label={title} title={title}>
      <svg viewBox="0 0 24 24" aria-hidden="true" key={theme}>
        <path d={icon} />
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
