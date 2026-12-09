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
import { useEffect } from 'react'

/**
 * Body attribute telling the injected Fluxgate header (`web/brand/fg-nav.js`)
 * that the console sidebar already carries the site links, so on phones it
 * hides its own site-navigation button and the sidebar trigger becomes the
 * single menu entry. Older headers ignore it; older consoles never set it.
 */
export const SITE_NAV_IN_SIDEBAR_ATTR = 'data-fg-site-nav-in-sidebar'

/**
 * Phone breakpoint shared with `web/brand/fg-nav.js`, which switches from the
 * inline site links to its phone layout at `max-width: 760px`. The sidebar's
 * site group and 44px tap targets use the same query so every width has
 * exactly one set of site links. `tools/site-check` keeps the two in sync.
 */
export const FLUXGATE_PHONE_QUERY = '(max-width: 760px)'

/**
 * Sets {@link SITE_NAV_IN_SIDEBAR_ATTR} while the console sidebar is mounted.
 * Call it from the always-mounted sidebar shell: on phones the sheet content
 * (and `SidebarSiteNav`) only mounts once the menu is opened.
 */
export function useAnnounceSiteNavInSidebar() {
  useEffect(() => {
    document.body.setAttribute(SITE_NAV_IN_SIDEBAR_ATTR, '')
    return () => document.body.removeAttribute(SITE_NAV_IN_SIDEBAR_ATTR)
  }, [])
}
