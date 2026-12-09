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
import { afterEach, beforeEach, describe, expect, test, vi } from 'vitest'

import { INTERFACE_LANGUAGE_STORAGE_KEY } from '../languages'

// Re-run ../config the way the app boots. i18next itself is an external
// dependency, so the shared instance is re-initialised; wait for that to finish.
async function bootI18n() {
  vi.resetModules()
  const i18next = (await import('i18next')).default
  // init() merges into existing options; drop the fixed `lng: 'en'` that
  // test-setup.ts gave the shared instance so detection runs as in the app.
  delete i18next.options.lng
  const initialized = new Promise<void>((resolve) => {
    i18next.on('initialized', function handleInitialized() {
      i18next.off('initialized', handleInitialized)
      resolve()
    })
  })
  const module = await import('../config')
  await initialized
  return module.default
}

describe('interface language default', () => {
  beforeEach(() => {
    window.localStorage.clear()
    document.documentElement.lang = 'en'
  })

  afterEach(() => {
    window.localStorage.clear()
    vi.restoreAllMocks()
  })

  test('nothing stored and an English browser locale resolves to Simplified Chinese', async () => {
    vi.spyOn(window.navigator, 'language', 'get').mockReturnValue('en-US')
    vi.spyOn(window.navigator, 'languages', 'get').mockReturnValue(['en-US'])

    const i18n = await bootI18n()

    expect(i18n.resolvedLanguage).toBe('zhCN')
    expect(i18n.t('Overview')).toBe('概览')
  })

  test('a stale i18nextLng value of en is ignored and the console stays Chinese', async () => {
    window.localStorage.setItem('i18nextLng', 'en')

    const i18n = await bootI18n()

    expect(i18n.resolvedLanguage).toBe('zhCN')
  })

  test('an explicit stored choice of English is honoured', async () => {
    window.localStorage.setItem(INTERFACE_LANGUAGE_STORAGE_KEY, 'en')

    const i18n = await bootI18n()

    expect(i18n.resolvedLanguage).toBe('en')
    expect(i18n.t('Overview')).toBe('Overview')
  })

  test('an unsupported stored value falls back to Simplified Chinese', async () => {
    window.localStorage.setItem(INTERFACE_LANGUAGE_STORAGE_KEY, 'de')

    const i18n = await bootI18n()

    expect(i18n.resolvedLanguage).toBe('zhCN')
  })

  test('html lang follows the interface language, including a later switch', async () => {
    const i18n = await bootI18n()
    expect(document.documentElement.lang).toBe('zh-CN')

    await i18n.changeLanguage('zhTW')

    expect(document.documentElement.lang).toBe('zh-TW')
    expect(window.localStorage.getItem(INTERFACE_LANGUAGE_STORAGE_KEY)).toBe(
      'zhTW'
    )
  })
})
