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

export const apiOrigin = 'https://fluxgate.tech'
