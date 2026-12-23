// Every same-origin destination the site links to. tools/site-check verifies
// the console paths against the sub2api router, so keep them all here.
export const pages = {
  home: '/',
  models: '/models.html',
  docs: '/docs.html',
  playground: '/playground.html',
} as const

export const consolePaths = {
  login: '/login',
  register: '/register',
  dashboard: '/dashboard',
  keys: '/keys',
  usage: '/usage',
  profile: '/profile',
} as const

// PLACEHOLDERS: fill in all five values from the final installer before this is merged.
// tools/site-check fails until then.
export const windowsClient = {
  version: '0.6.6',
  href: '/download/Fluxgate-Setup-0.6.6-x64.exe',
  file: 'Fluxgate-Setup-0.6.6-x64.exe',
  sha256: '0847a28768e674fd4113c7f2d20ae1523a38681854161750255b832797ebb531',
  size: '264,344,933 字节，约 252.10 MiB',
  checksums: '/download/SHA256SUMS.txt',
} as const

export const apiOrigin = 'https://fluxgate.tech'
