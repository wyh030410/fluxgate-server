import { createContext, useContext, useEffect, useState, type ReactNode } from 'react'
import { loadSession, type Session } from './lib/auth.ts'
import { loadSettings, type PublicSettings } from './lib/settings.ts'

interface SiteState {
  /** `undefined` until the login state is known; `null` for a guest. */
  session: Session | null | undefined
  /** `null` until loaded, or when the settings cannot be read. */
  settings: PublicSettings | null
}

const Site = createContext<SiteState>({ session: undefined, settings: null })
export const useSite = () => useContext(Site)

export function SiteProvider({ children }: { children: ReactNode }) {
  const [session, setSession] = useState<SiteState['session']>(undefined)
  const [settings, setSettings] = useState<PublicSettings | null>(null)

  useEffect(() => {
    // A failed check only costs the signed-in header; public content stays usable.
    loadSession().then(setSession, () => setSession(null))
    loadSettings().then(setSettings, () => undefined)
  }, [])

  return <Site value={{ session, settings }}>{children}</Site>
}
