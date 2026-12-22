import { api } from './api.ts'

/** The part of GET /api/v1/settings/public that the site uses. */
export interface PublicSettings {
  registration_enabled: boolean
  contact_info: string
  server_timezone: string
}

export const loadSettings = () => api<PublicSettings>('/settings/public')
