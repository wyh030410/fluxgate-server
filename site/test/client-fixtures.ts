/** A valid /client/latest.json. The size and version are made up. */
export const CLIENT = { version: '9.8.7', file: 'Fluxgate-Setup-9.8.7-x64.exe', sha256: '0123456789abcdef'.repeat(4), size: 264344933, date: '2026-12-24' }
interface Answer {
  status?: number
  type?: string
  body?: string
  redirect?: boolean
}
const manifest = (changes: Record<string, unknown> = {}): Answer => ({ body: JSON.stringify({ ...CLIENT, ...changes }) })
/** Answers to /client/latest.json that must not produce a download entry. `redirect` leads to another origin with a valid manifest. */
export const BAD_CLIENTS: Record<string, Answer> = {
  'sha256 too short': manifest({ sha256: 'abc' }),
  'sha256 in capitals': manifest({ sha256: CLIENT.sha256.toUpperCase() }),
  'file of another version': manifest({ file: 'Fluxgate-Setup-9.8.6-x64.exe' }),
  'file is an address': manifest({ file: 'https://other.example/Fluxgate-Setup-9.8.7-x64.exe' }),
  'version with a suffix': manifest({ version: '9.8.7-beta', file: 'Fluxgate-Setup-9.8.7-beta-x64.exe' }),
  'version part over four digits': manifest({ version: '9.8.10000', file: 'Fluxgate-Setup-9.8.10000-x64.exe' }),
  'size is a string': manifest({ size: '264344933' }),
  'size is zero': manifest({ size: 0 }),
  'date does not exist': manifest({ date: '2026-02-30' }),
  'date is missing': manifest({ date: undefined }),
  'not JSON': { body: 'version 9.8.7' },
  'an HTML page': { type: 'text/html; charset=utf-8', body: '<!doctype html><title>Fluxgate</title>' },
  'valid JSON sent as HTML': { type: 'text/html', ...manifest() },
  'too large': manifest({ note: 'x'.repeat(5000) }),
  'server error': { status: 500, ...manifest() },
  'redirect to another origin': { redirect: true },
}
