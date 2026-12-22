import { StrictMode, type ReactNode } from 'react'
import { createRoot } from 'react-dom/client'
import { Footer } from './components/Footer.tsx'
import { Header } from './components/Header.tsx'
import { SiteProvider } from './session.tsx'
import './style.css'

export function mount(page: ReactNode) {
  createRoot(document.getElementById('root')!).render(
    <StrictMode>
      <SiteProvider>
        <Header />
        {page}
        <Footer />
      </SiteProvider>
    </StrictMode>,
  )
}
