// This site is dark only. The console after it follows the system unless `theme` is set, so a visitor
// who has not chosen there gets the dark one as well. Files here are cached for good: rename to change.
try {
  if (!localStorage.getItem('theme')) localStorage.setItem('theme', 'dark')
} catch {
  // Storage may be blocked; the console then follows the system.
}
