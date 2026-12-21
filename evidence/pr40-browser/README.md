# PR40 browser acceptance

From `preview/`, run `npm run build` then `npm run test:live-fixtures`.
The command starts and closes its own loopback static server, drives Chrome
against `dist`, and never calls a paid endpoint.

`requests.json` records production-path pricing requests; the per-scenario
JSON and `1280`/`390` images cover normal, empty, 500, timeout, and partial
pricing responses. `home-layout.json`, `home-1280.png`, and `home-390.png`
record the homepage at real `window.innerWidth` 1280 and 390 CSS px. The test
asserts that navigation, title, both Windows download links, and the r3 note
are visible and horizontally within each viewport.
