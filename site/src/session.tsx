import { createContext, useCallback, useContext, useEffect, useState, type ReactNode } from 'react'
import { loadSession, type Session } from './lib/auth.ts'
import { loadPlaza, type Plaza } from './lib/plaza.ts'
import { loadSettings, type PublicSettings } from './lib/settings.ts'

interface SiteState {
  /** `undefined` until the login state is known; `null` for a guest. */
  session: Session | null | undefined
  /** `null` until loaded, or when the settings cannot be read. */
  settings: PublicSettings | null
  /** Models and prices; `null` until loaded, or when they cannot be read. */
  plaza: Plaza | null
  plazaError: unknown
  reloadPlaza: () => void
}

const Site = createContext<SiteState>({
  session: undefined,
  settings: null,
  plaza: null,
  plazaError: null,
  reloadPlaza: () => undefined,
})
export const useSite = () => useContext(Site)

export function SiteProvider({ children }: { children: ReactNode }) {
  const [session, setSession] = useState<SiteState['session']>(undefined)
  const [settings, setSettings] = useState<PublicSettings | null>(null)
  const [plaza, setPlaza] = useState<Plaza | null>(null)
  const [plazaError, setPlazaError] = useState<unknown>(null)
  const ready = session !== undefined
  const token = session?.token

  useEffect(() => {
    // A failed check only costs the signed-in header; public content stays usable.
    loadSession().then(setSession, () => setSession(null))
    loadSettings().then(setSettings, () => undefined)
  }, [])

  const reloadPlaza = useCallback(() => {
    setPlazaError(null)
    loadPlaza(token).then(setPlaza, setPlazaError)
  }, [token])
  useEffect(() => {
    if (ready) reloadPlaza()
  }, [ready, reloadPlaza])

  return <Site value={{ session, settings, plaza, plazaError, reloadPlaza }}>{children}</Site>
}
