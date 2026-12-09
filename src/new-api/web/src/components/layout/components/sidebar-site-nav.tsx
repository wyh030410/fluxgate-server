/*
Copyright (C) 2023-2026 QuantumNous

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU Affero General Public License as
published by the Free Software Foundation, either version 3 of the
License, or (at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
GNU Affero General Public License for more details.

You should have received a copy of the GNU Affero General Public License
along with this program. If not, see <https://www.gnu.org/licenses/>.

For commercial licensing, please contact support@quantumnous.com
*/
import { BookOpen, Download, House, LayoutGrid } from 'lucide-react'
import { useTranslation } from 'react-i18next'

import {
  SidebarGroup,
  SidebarGroupLabel,
  SidebarMenu,
  SidebarMenuButton,
  SidebarMenuItem,
  useSidebar,
} from '@/components/ui/sidebar'

/**
 * Fluxgate site links shown in the mobile sidebar sheet, so phones get one
 * menu with both the site navigation and the console sections. Desktop keeps
 * the site links in the header bar and renders nothing here. The sidebar shell
 * pairs it with `useAnnounceSiteNavInSidebar`.
 */
export function SidebarSiteNav() {
  const { t } = useTranslation()
  const { isMobile } = useSidebar()

  if (!isMobile) return null

  // The static Fluxgate pages served next to the console. They are separate
  // documents, so they are plain links (full page loads), not router links.
  const links = [
    { title: t('Site home'), href: '/', icon: House },
    { title: t('Model Plaza'), href: '/models.html', icon: LayoutGrid },
    { title: t('Docs'), href: '/docs.html', icon: BookOpen },
    { title: t('Download client'), href: '/#download', icon: Download },
  ]

  return (
    <SidebarGroup className='px-2 py-1' data-fg-site-nav=''>
      <SidebarGroupLabel className='text-muted-foreground/70 px-2 text-[11px] font-medium tracking-wider uppercase'>
        {t('Fluxgate site')}
      </SidebarGroupLabel>
      <SidebarMenu>
        {links.map((link) => (
          <SidebarMenuItem key={link.href}>
            <SidebarMenuButton render={<a href={link.href} />}>
              <link.icon className='shrink-0' aria-hidden='true' />
              <span className='min-w-0 flex-1 truncate'>{link.title}</span>
            </SidebarMenuButton>
          </SidebarMenuItem>
        ))}
      </SidebarMenu>
    </SidebarGroup>
  )
}
