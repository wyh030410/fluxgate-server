# Fluxgate public React preview

An isolated, nginx-compatible static preview. It does not replace the legacy `web/` pages or modify console routing.

```powershell
cd preview
$env:npm_config_cache = 'F:\npm-cache'
npm ci
npm run dev
npm run build
```

Serve `preview/dist` at `/preview/`. The included nginx snippet keeps legacy HTML and deep download links untouched. The production build contains no fixture route, fixture query switch, or loopback port: the model page requests same-origin `/api/pricing` and `/plaza/official.json` only.

```powershell
# Static-dist acceptance only. It starts and closes its own isolated loopback
# server, drives installed Chrome headlessly, and writes DOM/network/screenshots.
npm run build
npm run test:live-fixtures
```

The acceptance service exists only in `test/live-fixtures.mjs`. It serves fixture responses at the production path `/api/pricing`; it never adds a route to Vite or `dist` and never calls a paid endpoint.

## Dependencies and credits

React 19.3.1, React DOM 19.3.1, Vite 8.4.5 and @vitejs/plugin-react 6.3.1 are pinned in `package-lock.json` (MIT; see package metadata and `THIRD_PARTY_NOTICES.md`). The visual layer is local CSS; no code/assets are copied from React Bits, Aceternity, libraries.dev, Motion Primitives or Animate UI. Their public pages are design references only: [React Bits](https://reactbits.dev/), [Aceternity Card Spotlight](https://ui.aceternity.com/components/card-spotlight), [Aceternity Liquid Glass](https://ui.aceternity.com/components/liquid-glass), [Metal](https://libraries.dev/metal.html), [Beam](https://libraries.dev/beam.html), [Orbs](https://libraries.dev/orbs.html), [Motion Primitives](https://motion-primitives.com/), [Animate UI](https://animate-ui.com/).

## Component-reference differences

The homepage uses one local CSS background (`.beams`) rather than React Bits
Beams/Liquid Chrome, and uses ordinary bordered cards rather than Aceternity
Liquid Glass or Spotlight Card. Its waiting client sketch is static CSS rather
than libraries.dev Orbs. This preserves the requested visual intent while
avoiding WebGL, pointer tracking, and unverified third-party component terms.
