import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import { BrowserRouter } from 'react-router-dom'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import './index.css'
import App from './App'
import { AuthProvider } from './hooks/useAuth'
import { ToastProvider } from './components/ui/Toast'
import { PwaProvider } from './hooks/usePwa'
import { OfflineProvider } from './hooks/useOffline'
import { restorePersistedQueryCache } from './lib/offline/query-cache'

const queryClient = new QueryClient({
  defaultOptions: {
    queries: {
      staleTime: 30_000,
      // Keep loaded data in memory long enough for the IndexedDB snapshot to
      // remain useful across navigation. A page whose fetch fails offline still
      // renders its restored data instead of dropping to an empty state.
      gcTime: 7 * 24 * 60 * 60 * 1000,
      retry: 1,
      refetchOnWindowFocus: false,
    },
  },
})

/**
 * Restore the last successful query snapshot BEFORE the first render, so a
 * browser refresh while the Django server is down boots straight into cached
 * data rather than flashing empty pages. Storage failure is non-fatal: the app
 * starts with an empty cache exactly as it did before this layer existed.
 */
async function start() {
  try {
    await restorePersistedQueryCache(queryClient)
  } catch {
    /* IndexedDB unavailable — continue with an in-memory cache */
  }

  createRoot(document.getElementById('root')!).render(
    <StrictMode>
      <QueryClientProvider client={queryClient}>
        <BrowserRouter>
          <AuthProvider>
            <ToastProvider>
              <PwaProvider>
                <OfflineProvider>
                  <App />
                </OfflineProvider>
              </PwaProvider>
            </ToastProvider>
          </AuthProvider>
        </BrowserRouter>
      </QueryClientProvider>
    </StrictMode>,
  )
}

void start()
