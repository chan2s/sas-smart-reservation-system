import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  type ReactNode,
} from 'react'
import { useRegisterSW } from 'virtual:pwa-register/react'
import { useToast } from '@/components/ui/Toast'

interface PwaContextValue {
  /** The shell has been precached and can open offline. */
  offlineReady: boolean
  /** A new service worker is waiting; the user chooses when to update. */
  updateAvailable: boolean
  acceptUpdate: () => void
  dismissUpdate: () => void
}

const PwaContext = createContext<PwaContextValue | null>(null)

/**
 * PWA runtime state for offline readiness and service-worker updates.
 *
 * The service worker is registered here (with `registerType: 'prompt'`), so an
 * update is offered to the user rather than forced — an auto-reload must never
 * interrupt an in-progress reservation workflow.
 */
export function PwaProvider({ children }: { children: ReactNode }) {
  const { toast } = useToast()

  const {
    offlineReady: [offlineReady],
    needRefresh: [needRefresh, setNeedRefresh],
    updateServiceWorker,
  } = useRegisterSW({
    immediate: true,
    onRegisterError: (error) => {
      // A failed registration must never take the app down; it only means the
      // enhanced offline shell is unavailable.
      console.warn('[pwa] service worker registration failed', error)
    },
  })

  useEffect(() => {
    // The dev service worker registers without precaching anything, so the
    // "opens offline" claim is only true for production builds.
    if (offlineReady && !import.meta.env.DEV) {
      toast('GSO RESERVE is ready to open without a connection.', 'info')
    }
  }, [offlineReady, toast])

  const acceptUpdate = useCallback(() => {
    void updateServiceWorker()
  }, [updateServiceWorker])

  const dismissUpdate = useCallback(() => setNeedRefresh(false), [setNeedRefresh])

  const value = useMemo<PwaContextValue>(
    () => ({
      offlineReady,
      updateAvailable: needRefresh,
      acceptUpdate,
      dismissUpdate,
    }),
    [offlineReady, needRefresh, acceptUpdate, dismissUpdate],
  )

  return <PwaContext.Provider value={value}>{children}</PwaContext.Provider>
}

export function usePwa(): PwaContextValue {
  const context = useContext(PwaContext)
  if (!context) throw new Error('usePwa must be used within PwaProvider')
  return context
}
