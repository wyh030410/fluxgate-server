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
import { render, renderHook, screen, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { afterEach, describe, expect, it, vi } from 'vitest'

import {
  Sidebar,
  SidebarContent,
  SidebarMenu,
  SidebarMenuButton,
  SidebarMenuItem,
  SidebarProvider,
  SidebarTrigger,
} from '@/components/ui/sidebar'

import {
  SITE_NAV_IN_SIDEBAR_ATTR,
  useAnnounceSiteNavInSidebar,
} from '../../lib/site-nav-in-sidebar'
import { SidebarDownloadEntry, SidebarSiteNav } from '../sidebar-site-nav'

const SITE_LINKS = [
  ['Site home', '/'],
  ['Model Plaza', '/models.html'],
  ['Docs', '/docs.html'],
  ['Download client', '/#download'],
] as const

const originalWidth = window.innerWidth

// jsdom has no layout, so evaluate `max-width` queries against the width the
// test sets. That drives both the sidebar's < 768px sheet switch (innerWidth)
// and the 760px Fluxgate phone query (matchMedia).
function setViewportWidth(width: number) {
  Object.defineProperty(window, 'innerWidth', {
    configurable: true,
    value: width,
  })
  const matchMedia = window.matchMedia
  vi.spyOn(window, 'matchMedia').mockImplementation((query: string) => {
    const maxWidth = /max-width:\s*(\d+)px/.exec(query)
    if (!maxWidth) return matchMedia(query)
    return { ...matchMedia(query), matches: width <= Number(maxWidth[1]) }
  })
}

// Same order as AppSidebar: pinned download entry, console items, site group.
function renderSidebar() {
  return render(
    <SidebarProvider>
      <SidebarTrigger />
      <Sidebar>
        <SidebarDownloadEntry />
        <SidebarContent>
          <SidebarMenu>
            <SidebarMenuItem>
              <SidebarMenuButton render={<a href='/keys' />}>
                API Keys
              </SidebarMenuButton>
            </SidebarMenuItem>
          </SidebarMenu>
          <SidebarSiteNav />
        </SidebarContent>
      </Sidebar>
    </SidebarProvider>
  )
}

async function openMenu() {
  await userEvent.click(screen.getByRole('button', { name: 'Toggle Sidebar' }))
  return screen.findByRole('dialog')
}

afterEach(() => {
  setViewportWidth(originalWidth)
  document.body.removeAttribute(SITE_NAV_IN_SIDEBAR_ATTR)
})

describe('SidebarSiteNav', () => {
  it('lists every site page as a full-page link when the phone menu opens', async () => {
    setViewportWidth(390)
    renderSidebar()

    const menu = await openMenu()
    for (const [name, href] of SITE_LINKS) {
      expect(within(menu).getByRole('link', { name })).toHaveAttribute(
        'href',
        href
      )
    }
  })

  it('pins the download entry above the console items so it is visible as soon as the phone menu opens', async () => {
    setViewportWidth(390)
    renderSidebar()

    const menu = await openMenu()
    const links = within(menu).getAllByRole('link')
    expect(links[0]).toHaveAccessibleName('Download client')
    expect(links[0]).toHaveAttribute('href', '/#download')
    expect(links[0].closest('[data-sidebar=header]')).not.toBeNull()
    // Exactly one download link: it moved out of the site group, not copied.
    expect(
      within(menu).getAllByRole('link', { name: 'Download client' })
    ).toHaveLength(1)
  })

  it('shows the site links in the drawer at 760px, the header phone breakpoint', async () => {
    setViewportWidth(760)
    renderSidebar()

    const menu = await openMenu()
    expect(within(menu).getByRole('link', { name: 'Docs' })).toBeVisible()
    expect(
      within(menu).getByRole('link', { name: 'Download client' })
    ).toBeVisible()
  })

  it.each([761, 767])(
    'keeps the drawer free of site links at %ipx, where the header still shows them inline',
    async (width) => {
      setViewportWidth(width)
      renderSidebar()

      const menu = await openMenu()
      expect(
        within(menu).queryByRole('link', { name: 'Docs' })
      ).not.toBeInTheDocument()
      expect(
        within(menu).queryByRole('link', { name: 'Download client' })
      ).not.toBeInTheDocument()
    }
  )

  it.each([390, 761, 764, 767])(
    'gives every drawer item a 44px tap target at %ipx',
    async (width) => {
      setViewportWidth(width)
      renderSidebar()

      const menu = await openMenu()
      // jsdom has no layout: assert the sheet carries the unconditional
      // min-h-11 rule for its menu buttons (no phone-only media query).
      expect(menu.className).toContain(
        '[&_[data-sidebar=menu-button]]:min-h-11'
      )
      expect(menu.className).not.toMatch(/@media\(max-width:\d+px\)/)
      expect(
        within(menu).getByRole('link', { name: 'API Keys' })
      ).toHaveAttribute('data-sidebar', 'menu-button')
    }
  )

  it.each([768, 1440])(
    'renders no site links at %ipx, where the sidebar is docked and the header shows them',
    (width) => {
      setViewportWidth(width)
      renderSidebar()

      expect(screen.queryByRole('dialog')).not.toBeInTheDocument()
      expect(
        screen.queryByRole('link', { name: 'Docs' })
      ).not.toBeInTheDocument()
      expect(
        screen.queryByRole('link', { name: 'Download client' })
      ).not.toBeInTheDocument()
    }
  )

  it('marks <body> while the sidebar shell is mounted so the injected header hides its own phone menu', () => {
    const hook = renderHook(() => useAnnounceSiteNavInSidebar())

    expect(document.body).toHaveAttribute(SITE_NAV_IN_SIDEBAR_ATTR)

    hook.unmount()
    expect(document.body).not.toHaveAttribute(SITE_NAV_IN_SIDEBAR_ATTR)
  })
})
