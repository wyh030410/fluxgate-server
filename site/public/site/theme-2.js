// Runs before the first paint. The page CSP allows no inline script. Files here are cached for good: rename to change.
// `theme` is the key of the sub2api console: light, dark, or absent to follow the system.
{
  let choice = null
  try {
    choice = localStorage.getItem('theme')
  } catch {
    // Storage may be blocked; the system setting applies.
  }
  const dark = choice === 'dark' || (choice !== 'light' && matchMedia('(prefers-color-scheme: dark)').matches)
  document.documentElement.dataset.theme = dark ? 'dark' : 'light'
}
