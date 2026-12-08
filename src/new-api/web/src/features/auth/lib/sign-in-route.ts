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
import { redirect } from '@tanstack/react-router'
import { z } from 'zod'

import { resolveAuthentication } from '@/lib/auth-session'
import { useAuthStore } from '@/stores/auth-store'

import { isServerRenderedRedirect, sanitizeAuthRedirect } from './auth-redirect'

export const signInSearchSchema = z.object({
  redirect: z.string().optional(),
})

/**
 * Shared beforeLoad of the sign-in routes (/sign-in and /login): a visitor who
 * already has a session goes straight to the sanitized redirect target.
 */
export async function signInBeforeLoad(options: {
  search: z.infer<typeof signInSearchSchema>
}): Promise<void> {
  // 根 guard 可能因为没有会话提示而跳过了 refresh。此处必须回源确认，
  // 否则持有有效 Refresh Cookie 的用户会被要求重新输入密码。
  await resolveAuthentication()

  const { auth } = useAuthStore.getState()

  // 如果已经有用户信息，说明已登录
  if (!auth.user) return
  const target =
    sanitizeAuthRedirect(options.search.redirect, window.location.origin) ??
    '/dashboard'
  if (isServerRenderedRedirect(target)) {
    window.location.replace(target)
    // Keep the router waiting while the browser leaves the SPA.
    await new Promise<never>(() => {})
  }
  throw redirect({ href: target, replace: true })
}
