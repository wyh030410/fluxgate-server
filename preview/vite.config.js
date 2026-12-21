import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

export default defineConfig({
  plugins: [react(), {
    name: 'local-command-mock',
    configureServer(server) {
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
