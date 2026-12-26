import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

// Static pages served by nginx from the site root. Hashed files go to
// /site/ because /assets/ on the same host belongs to the sub2api console.
export default defineConfig({
  plugins: [react()],
  base: '/',
  build: {
    outDir: 'dist',
    emptyOutDir: true,
    assetsDir: 'site',
    // The CSP blocks data: addresses.
    assetsInlineLimit: 0,
    rollupOptions: {
      input: { home: 'home.html', models: 'models.html', docs: 'docs.html', playground: 'playground.html', connect: 'connect.html' },
    },
  },
  // Local development against a running sub2api: SUB2API_URL=http://127.0.0.1:8080 npm run dev
  server: process.env.SUB2API_URL
    ? { proxy: { '/api': process.env.SUB2API_URL, '/v1': process.env.SUB2API_URL } }
    : undefined,
})
