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

export const windowsClient = {
  version: '0.6.3 r3',
  href: '/download/Fluxgate-Setup-0.6.3-r3-x64.exe',
  file: 'Fluxgate-Setup-0.6.3-r3-x64.exe',
  sha256: 'E5123A9A9AB57867D350F560BA3BC8CCDC0BCE715A86FF97F8A0F4D1CABD1524',
  size: '258,413,809 字节，约 246.44 MiB',
  checksums: '/download/SHA256SUMS.txt',
} as const

export const apiOrigin = 'https://fluxgate.tech'
