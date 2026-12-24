import { pages } from '../lib/links.ts'
import { useSite } from '../session.tsx'

export function Footer() {
  const { settings } = useSite()
  const contact = settings?.contact_info?.trim()
  return (
    <footer className="siteFooter">
      <div>
        <span>Fluxgate</span>
        <nav aria-label="页脚">
          <a href={pages.models}>模型广场</a>
          <a href={pages.docs}>文档</a>
          <a href="/legal/terms">服务条款</a>
          <a href="/legal/privacy">隐私政策</a>
        </nav>
        {contact && <span className="contact">联系我们：{contact}</span>}
      </div>
    </footer>
  )
}
