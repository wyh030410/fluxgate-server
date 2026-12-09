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
import {
  BookOpen,
  ChevronRight,
  Download,
  House,
  LayoutGrid,
} from 'lucide-react'
import { useTranslation } from 'react-i18next'

import {
  SidebarGroup,
  SidebarGroupLabel,
  SidebarHeader,
  SidebarMenu,
  SidebarMenuButton,
  SidebarMenuItem,
} from '@/components/ui/sidebar'
import { useMediaQuery } from '@/hooks/use-media-query'

import { FLUXGATE_PHONE_QUERY } from '../lib/site-nav-in-sidebar'

/** Where the site's client download section lives (static home page). */
export const DOWNLOAD_CLIENT_HREF = '/#download'

// Not `useSidebar().isMobile` (< 768px): between 761px and 767px the header
// still shows its inline site links (download included), so the drawer must
// not repeat them.
function useIsFluxgatePhone() {
  return useMediaQuery(FLUXGATE_PHONE_QUERY)
}

/**
 * The "download client" entry, pinned to the top of the phone drawer so it is
 * visible as soon as the menu opens instead of sitting below the console
 * sections. It lives inside the single phone menu; it is not a second menu.
 * Wider screens show the same link inline in the header and render nothing here.
 */
export function SidebarDownloadEntry() {
  const { t } = useTranslation()
  const isPhone = useIsFluxgatePhone()

  if (!isPhone) return null

  return (
    <SidebarHeader
      className='border-sidebar-border border-b px-2 pt-2 pb-2'
      data-fg-download-entry=''
    >
      <SidebarMenu>
        <SidebarMenuItem>
          <SidebarMenuButton
            render={<a href={DOWNLOAD_CLIENT_HREF} />}
            className='border-sidebar-border bg-sidebar-accent/60 hover:bg-sidebar-accent h-auto min-h-12 gap-3 border px-3 py-2 font-medium'
          >
            <span
              className='bg-sidebar-primary text-sidebar-primary-foreground flex size-7 shrink-0 items-center justify-center rounded-md'
              aria-hidden='true'
            >
              <Download className='size-4' />
            </span>
            <span className='min-w-0 flex-1 truncate'>
              {t('Download client')}
            </span>
            <ChevronRight
              className='text-muted-foreground size-4 shrink-0'
              aria-hidden='true'
            />
          </SidebarMenuButton>
        </SidebarMenuItem>
      </SidebarMenu>
    </SidebarHeader>
  )
}

/**
 * Fluxgate site links shown in the mobile sidebar sheet, so phones get one
 * menu with both the site navigation and the console sections. Wider screens
 * keep the site links in the header bar and render nothing here. The download
 * link is pinned at the top of the drawer by {@link SidebarDownloadEntry}. The
 * sidebar shell pairs both with `useAnnounceSiteNavInSidebar`.
 */
export function SidebarSiteNav() {
  const { t } = useTranslation()
  const isPhone = useIsFluxgatePhone()

  if (!isPhone) return null

  // The static Fluxgate pages served next to the console. They are separate
  // documents, so they are plain links (full page loads), not router links.
  const links = [
    { title: t('Site home'), href: '/', icon: House },
    { title: t('Model Plaza'), href: '/models.html', icon: LayoutGrid },
    { title: t('Docs'), href: '/docs.html', icon: BookOpen },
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
