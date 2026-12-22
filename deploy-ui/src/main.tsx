import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { WagmiProvider } from 'wagmi'
import App, { embeddedRelease } from './App'
import { CeremonyStart } from './CeremonyStart'
import { wagmiConfig } from './wagmi'
import './fonts/fonts.css'
import './styles.css'

const queryClient = new QueryClient()
const preview = __CEREMONY_PACKAGE__ === null && !new URLSearchParams(window.location.search).has('plan')

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <CeremonyStart plan={embeddedRelease.value?.plan.value} preview={preview}>
      <WagmiProvider config={wagmiConfig}>
        <QueryClientProvider client={queryClient}>
          <App />
        </QueryClientProvider>
      </WagmiProvider>
    </CeremonyStart>
  </StrictMode>,
)
