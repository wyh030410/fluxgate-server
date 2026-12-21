import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

export default defineConfig({
  // The built preview is deliberately static. Fixture routes stay in tests.
  plugins: [react()],
  base: '/preview/',
  build: { outDir: 'dist', emptyOutDir: true, rollupOptions: { input: { index: 'index.html', models: 'models.html', docs: 'docs.html' } } },
})
