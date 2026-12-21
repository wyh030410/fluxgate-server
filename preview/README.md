# Fluxgate public React preview

An isolated, nginx-compatible static preview. It does not replace the legacy `web/` pages or modify console routing.

```powershell
cd preview
$env:npm_config_cache = 'F:\npm-cache'
npm ci
npm run dev
npm run build
```

Serve `preview/dist` at `/preview/`. The included nginx snippet keeps legacy HTML and deep download links untouched.

## Dependencies and credits

Only React, React DOM and Vite are installed (MIT). The visual language is implemented locally in CSS; no code/assets are copied from React Bits, Aceternity, libraries.dev, Motion Primitives or Animate UI. Their public pages are design references only: [React Bits](https://reactbits.dev/), [Aceternity Card Spotlight](https://ui.aceternity.com/components/card-spotlight), [Aceternity Liquid Glass](https://ui.aceternity.com/components/liquid-glass), [Metal](https://libraries.dev/metal.html), [Beam](https://libraries.dev/beam.html), [Orbs](https://libraries.dev/orbs.html), [Motion Primitives](https://motion-primitives.com/), [Animate UI](https://animate-ui.com/).
