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
import { afterEach, describe, expect, it } from 'vitest'

import {
  Sidebar,
  SidebarContent,
  SidebarProvider,
  SidebarTrigger,
} from '@/components/ui/sidebar'

import {
  SITE_NAV_IN_SIDEBAR_ATTR,
  useAnnounceSiteNavInSidebar,
} from '../../lib/site-nav-in-sidebar'
import { SidebarSiteNav } from '../sidebar-site-nav'

const SITE_LINKS = [
  ['Site home', '/'],
  ['Model Plaza', '/models.html'],
  ['Docs', '/docs.html'],
  ['Download client', '/#download'],
] as const

const originalWidth = window.innerWidth

function setViewportWidth(width: number) {
  Object.defineProperty(window, 'innerWidth', {
    configurable: true,
    value: width,
  })
}

function renderSidebar() {
  return render(
    <SidebarProvider>
      <SidebarTrigger />
      <Sidebar>
        <SidebarContent>
          <SidebarSiteNav />
        </SidebarContent>
      </Sidebar>
    </SidebarProvider>
  )
}

afterEach(() => {
  setViewportWidth(originalWidth)
  document.body.removeAttribute(SITE_NAV_IN_SIDEBAR_ATTR)
})

describe('SidebarSiteNav', () => {
  it('lists every site page as a full-page link when the phone menu opens', async () => {
    setViewportWidth(390)
    renderSidebar()

    await userEvent.click(
      screen.getByRole('button', { name: 'Toggle Sidebar' })
    )

    const menu = await screen.findByRole('dialog')
    for (const [name, href] of SITE_LINKS) {
      expect(within(menu).getByRole('link', { name })).toHaveAttribute(
        'href',
        href
      )
    }
  })

  it('renders no site links on desktop, where the header bar shows them', () => {
    setViewportWidth(1440)
    renderSidebar()

    expect(screen.queryByRole('link', { name: 'Docs' })).not.toBeInTheDocument()
  })

  it('marks <body> while the sidebar shell is mounted so the injected header hides its own phone menu', () => {
    const hook = renderHook(() => useAnnounceSiteNavInSidebar())

    expect(document.body).toHaveAttribute(SITE_NAV_IN_SIDEBAR_ATTR)

    hook.unmount()
    expect(document.body).not.toHaveAttribute(SITE_NAV_IN_SIDEBAR_ATTR)
  })
})
