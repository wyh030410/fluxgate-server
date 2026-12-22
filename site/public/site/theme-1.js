// Runs before the first paint. The page CSP allows no inline script. Files here are cached for good: rename to change.
try {
  if (localStorage.getItem('theme') === 'light') document.documentElement.dataset.theme = 'light'
} catch {
  // Storage may be blocked; the dark default applies.
}
