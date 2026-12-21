import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

export default defineConfig({
  plugins: [react(), {
    name: 'local-command-mock',
    configureServer(server) {
      const fixture = (kind) => kind === 'empty' ? [] : [{ model_name: 'fixture-cache-tiers', vendor_id: 1, enable_groups: ['default', 'team'], model_ratio: 1, completion_ratio: 2, cache_ratio: 0, create_cache_ratio: 1.25, billing_mode: 'tiered_expr', billing_expr: 'tier("base", p * 2 + c * 4 + cr * 0 + cc * 1.25 + cc1h * 2.5)' }]
      server.middlewares.use('/mock/pricing', (req, res) => {
        const kind = new URL(req.url, 'http://local').searchParams.get('fixture') || 'normal'
        if (kind === 'timeout') return setTimeout(() => { res.statusCode = 504; res.end('timeout') }, 1500)
        if (kind === 'error') { res.statusCode = 500; return res.end('fixture error') }
        res.setHeader('content-type', 'application/json'); res.end(JSON.stringify({ data: fixture(kind), vendors: [{ id: 1, name: 'Fixture' }], group_ratio: { default: 1, team: 2 }, usable_group: {} }))
      })
      server.middlewares.use('/mock/official', (_, res) => { res.setHeader('content-type', 'application/json'); res.end(JSON.stringify({ updated: 'fixture', fx: { CNY: 7 }, models: { 'fixture-cache-tiers': [2, 4, 0, null, 'fixture'] } })) })
      server.middlewares.use('/mock/v1/chat/completions', (req, res) => {
        if (req.method !== 'POST') { res.statusCode = 405; return res.end('POST required') }
        let body = ''; req.on('data', chunk => body += chunk); req.on('end', () => {
          res.setHeader('content-type', 'application/json')
          res.end(JSON.stringify({ id: 'local-preview-mock', object: 'chat.completion', received: JSON.parse(body || '{}') }))
        })
      })
    }
  }],
  base: '/preview/',
  build: { outDir: 'dist', emptyOutDir: true, rollupOptions: { input: { index: 'index.html', models: 'models.html', docs: 'docs.html' } } },
})
