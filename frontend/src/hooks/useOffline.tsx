import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useRef,
  useState,
  type ReactNode,
} from 'react'
import { useQueryClient } from '@tanstack/react-query'
import { useAuth } from '@/hooks/useAuth'
import { useToast } from '@/components/ui/Toast'
import {
  browserOnline,
  getApiReachable,
  isEffectivelyOnline,
  setApiReachable,
} from '@/lib/offline/connectivity'
import { getBackupMeta } from '@/lib/offline/db'
import { probeBackend } from '@/lib/offline/health'
import { syncOfflineBackup, type SyncResult } from '@/lib/offline/sync'
import {
  getOperationCounts,
  syncPendingOperations,
  type OperationCounts,
} from '@/lib/offline/operations'

const OFFLINE_POLL_MS = 20000
/** Do not hammer the backend when several triggers fire close together. */
const MIN_PROBE_INTERVAL_MS = 5000
const SYNC_DEBOUNCE_MS = 4000
/** Retry pending operations while the app stays open and online. */
const OPERATION_SYNC_INTERVAL_MS = 60000

/**
 * One label for the whole connectivity + synchronization condition.
 *
 * `online` and `offline` are about the BACKEND (the health probe), not just
 * `navigator.onLine`. `reconnecting`, `synchronizing`, `sync-failed` and
 * `pending` describe work the offline layer still owes the user.
 */
export type ConnectionStatus =
  | 'online'
  | 'offline'
  | 'reconnecting'
  | 'synchronizing'
  | 'sync-failed'
  | 'pending'
  | 'synchronized'

interface OfflineContextValue {
  /** Browser + backend agree the API is usable. */
  online: boolean
  /** navigator.onLine only (may be true while the API is down). */
  browserOnline: boolean
  /** Last reachability probe result; null until the first probe. */
  apiReachable: boolean | null
  /** A reachability probe is in flight. */
  checking: boolean
  /** Coarse status for the header/banner indicator. */
  status: ConnectionStatus
  /** ISO timestamp of the last successful backup sync (null when none). */
  lastSyncedAt: string | null
  /** True when a usable backup exists for the current user. */
  hasBackup: boolean
  /** Human-readable reason the last backup sync failed, if any. */
  backupError: string | null
  /** Operations still waiting for backend confirmation. */
  pendingCount: number
  /** Operations the backend definitively rejected. */
  failedCount: number
  /** Last operation-sync error, if any. */
  syncError: string | null
  /** ISO timestamp of the last successful operation synchronization. */
  lastOperationSyncAt: string | null
  /** True while queued operations are being submitted. */
  syncing: boolean
  /** Probe the backend again now. */
  retryConnection: () => Promise<boolean>
  /** Force a backup refresh (no-op while offline). */
  syncNow: () => Promise<SyncResult | undefined>
  /** Submit queued operations now (also refreshes the backup on success). */
  synchronize: () => Promise<void>
  /** Re-read pending/failed counters (after the user retries/discards). */
  refreshOfflineState: () => Promise<void>
}

const OfflineContext = createContext<OfflineContextValue | null>(null)

/**
 * Connectivity + offline-backup orchestration.
 *
 * Backend reachability is probed explicitly (`/api/health/`), never inferred
 * from `navigator.onLine`. The provider keeps the shared connectivity store in
 * sync so the API client can block unqueued writes, refreshes the IndexedDB
 * backup only after a successful sync, and drains the pending-operation queue
 * whenever the backend becomes available.
 */
export function OfflineProvider({ children }: { children: ReactNode }) {
  const { user } = useAuth()
  const { toast } = useToast()
  const queryClient = useQueryClient()

  const [browserOnlineState, setBrowserOnlineState] = useState(browserOnline)
  const [apiReachableState, setApiReachableState] = useState<boolean | null>(getApiReachable)
  const [checking, setChecking] = useState(false)
  const [lastSyncedAt, setLastSyncedAt] = useState<string | null>(null)
  const [hasBackup, setHasBackup] = useState(false)
  const [backupError, setBackupError] = useState<string | null>(null)
  const [counts, setCounts] = useState<OperationCounts>({ pending: 0, failed: 0 })
  const [syncError, setSyncError] = useState<string | null>(null)
  const [lastOperationSyncAt, setLastOperationSyncAt] = useState<string | null>(null)
  const [syncing, setSyncing] = useState(false)

  const wasOffline = useRef(false)
  const syncDebounce = useRef<number | null>(null)

  // Probe bookkeeping: never run two probes at once, never hammer the backend
  // when several triggers fire together, and never write state after unmount.
  const mounted = useRef(true)
  const inFlightProbe = useRef<Promise<boolean> | null>(null)
  const inFlightController = useRef<AbortController | null>(null)
  const lastProbeAt = useRef(0)
  const lastKnownReachable = useRef<boolean | null>(getApiReachable())

  const applyReachability = useCallback((value: boolean | null) => {
    lastKnownReachable.current = value
    setApiReachableState(value)
    // Mirror into the store read synchronously by src/lib/api.ts.
    setApiReachable(value)
  }, [])

  useEffect(() => {
    mounted.current = true
    return () => {
      mounted.current = false
      // Abort an outstanding probe so it cannot resolve into a dead tree.
      inFlightController.current?.abort()
      inFlightController.current = null
      inFlightProbe.current = null
    }
  }, [])

  const runProbe = useCallback(
    async ({ force = false }: { force?: boolean } = {}): Promise<boolean> => {
      if (!mounted.current) return false
      // Join the probe already in flight instead of starting a second one.
      if (inFlightProbe.current) return inFlightProbe.current
      // Scheduled triggers (mount, offline poll) are rate limited; an explicit
      // user retry or a browser 'online' recovery signal (force) always probes.
      if (!force && Date.now() - lastProbeAt.current < MIN_PROBE_INTERVAL_MS) {
        return lastKnownReachable.current !== false
      }
      if (!browserOnline()) {
        applyReachability(false)
        return false
      }

      const controller = new AbortController()
      inFlightController.current = controller
      setChecking(true)

      const probe = probeBackend(controller.signal)
        .then((reachable) => {
          lastProbeAt.current = Date.now()
          if (mounted.current) applyReachability(reachable)
          return reachable
        })
        .finally(() => {
          if (inFlightProbe.current === probe) inFlightProbe.current = null
          if (inFlightController.current === controller) inFlightController.current = null
          if (mounted.current) setChecking(false)
        })

      inFlightProbe.current = probe
      return probe
    },
    [applyReachability],
  )

  // First probe on mount.
  useEffect(() => {
    void runProbe()
  }, [runProbe])

  // Browser connectivity events.
  useEffect(() => {
    const onOnline = () => {
      setBrowserOnlineState(true)
      // The browser just regained a network: probe immediately instead of
      // waiting for the offline poll interval, so recovery is instant.
      void runProbe({ force: true })
    }
    const onOffline = () => {
      setBrowserOnlineState(false)
      applyReachability(false)
    }
    window.addEventListener('online', onOnline)
    window.addEventListener('offline', onOffline)
    return () => {
      window.removeEventListener('online', onOnline)
      window.removeEventListener('offline', onOffline)
    }
  }, [runProbe, applyReachability])

  const online = browserOnlineState && apiReachableState !== false

  // While not effectively online, keep re-probing so recovery is detected even
  // when the browser still claims to be online.
  useEffect(() => {
    if (online) return
    const id = window.setInterval(() => {
      void runProbe()
    }, OFFLINE_POLL_MS)
    return () => window.clearInterval(id)
  }, [online, runProbe])

  // Reflect an existing backup on load / user change.
  useEffect(() => {
    let cancelled = false
    if (!user) {
      setLastSyncedAt(null)
      setHasBackup(false)
      setCounts({ pending: 0, failed: 0 })
      return
    }
    void getBackupMeta()
      .then((meta) => {
        if (cancelled) return
        if (meta.ownerId === user.id && meta.syncedAt) {
          setLastSyncedAt(meta.syncedAt)
          setHasBackup(true)
        } else {
          setLastSyncedAt(null)
          setHasBackup(false)
        }
      })
      .catch(() => {
        /* storage unavailable — no backup */
      })
    return () => {
      cancelled = true
    }
  }, [user])

  const refreshOfflineState = useCallback(async () => {
    if (!user) {
      setCounts({ pending: 0, failed: 0 })
      return
    }
    try {
      setCounts(await getOperationCounts(user.id))
    } catch {
      /* storage unavailable */
    }
  }, [user])

  // Counts also change right after a navigation/first load.
  useEffect(() => {
    void refreshOfflineState()
  }, [refreshOfflineState, online])

  const syncNow = useCallback(async (): Promise<SyncResult | undefined> => {
    if (!user) return undefined
    if (!isEffectivelyOnline()) return undefined
    const result = await syncOfflineBackup(user)
    if (result.ok) {
      setLastSyncedAt(result.syncedAt)
      setHasBackup(true)
      setBackupError(null)
    } else if (result.reason !== 'offline') {
      setBackupError(result.error ?? 'The offline backup could not be updated.')
    }
    return result
  }, [user])

  /**
   * Drain the pending-operation queue through the existing Django endpoints.
   * Nothing is reported as synchronized until the backend confirms it.
   */
  const synchronize = useCallback(async () => {
    if (!user || !isEffectivelyOnline()) return
    setSyncing(true)
    setSyncError(null)
    try {
      const summary = await syncPendingOperations(user.id)
      await refreshOfflineState()
      if (summary.synced > 0) {
        setLastOperationSyncAt(new Date().toISOString())
        toast(
          summary.synced === 1
            ? '1 saved change synchronized.'
            : `${summary.synced} saved changes synchronized.`,
          'success',
        )
        void queryClient.invalidateQueries({ queryKey: ['reservations'] })
        void queryClient.invalidateQueries({ queryKey: ['reservation'] })
        void queryClient.invalidateQueries({ queryKey: ['reservation-counts'] })
        void queryClient.invalidateQueries({ queryKey: ['calendar-events'] })
        void queryClient.invalidateQueries({ queryKey: ['summary'] })
        await syncNow()
      }
      if (summary.failed > 0) {
        setSyncError(
          summary.failed === 1
            ? 'One saved change was rejected by the server. Review it below.'
            : `${summary.failed} saved changes were rejected by the server.`,
        )
      }
    } catch (error) {
      setSyncError(error instanceof Error ? error.message : 'Synchronization failed.')
    } finally {
      if (mounted.current) setSyncing(false)
    }
  }, [user, refreshOfflineState, queryClient, syncNow, toast])

  // Sync on login and whenever connectivity is (re)gained, then drain the queue.
  useEffect(() => {
    if (!user || !online) return
    void syncNow()
    void synchronize()
  }, [user, online, syncNow, synchronize])

  // Periodic retry while the app stays open with queued work.
  useEffect(() => {
    if (!user || !online || counts.pending === 0) return
    const id = window.setInterval(() => {
      void synchronize()
    }, OPERATION_SYNC_INTERVAL_MS)
    return () => window.clearInterval(id)
  }, [user, online, counts.pending, synchronize])

  // Returning to the tab is a synchronization trigger as well.
  useEffect(() => {
    if (!user) return
    const onVisible = () => {
      if (document.visibilityState !== 'visible') return
      void refreshOfflineState()
      if (isEffectivelyOnline()) {
        void runProbe({ force: true })
        void synchronize()
      }
    }
    document.addEventListener('visibilitychange', onVisible)
    return () => document.removeEventListener('visibilitychange', onVisible)
  }, [user, refreshOfflineState, runProbe, synchronize])

  // Ask the browser to keep IndexedDB durable where supported. Failure is
  // harmless (the browser may evict storage under pressure).
  useEffect(() => {
    if (!user) return
    if (typeof navigator.storage?.persist !== 'function') return
    void navigator.storage.persist().catch(() => {})
  }, [user])

  // Announce restoration, and remember that we were offline.
  useEffect(() => {
    if (!online) {
      wasOffline.current = true
      return
    }
    if (wasOffline.current && user) {
      wasOffline.current = false
      toast('Connection restored.', 'success')
      // The backend is reachable again but `navigator.onLine` may never have
      // changed (a downed Django server does not fire the browser's `online`
      // event), so React Query would keep serving failed/stale queries. Mark
      // everything stale once; mounted pages refetch in the background.
      void queryClient.invalidateQueries()
    }
  }, [online, user, toast, queryClient])

  // Refresh the backup after successful reads of the cached datasets.
  useEffect(() => {
    if (!user) return
    const unsubscribe = queryClient.getQueryCache().subscribe((event) => {
      const key = Array.isArray(event.query.queryKey) ? event.query.queryKey[0] : undefined
      if (
        event.query.state.status === 'success' &&
        (key === 'facilities' || key === 'equipment' || key === 'reservations')
      ) {
        if (syncDebounce.current) window.clearTimeout(syncDebounce.current)
        syncDebounce.current = window.setTimeout(() => {
          void syncNow()
        }, SYNC_DEBOUNCE_MS)
      }
    })
    return () => {
      unsubscribe()
      if (syncDebounce.current) window.clearTimeout(syncDebounce.current)
    }
  }, [queryClient, user, syncNow])

  const retryConnection = useCallback(async () => {
    const reachable = await runProbe({ force: true })
    if (reachable) {
      void synchronize()
      void syncNow()
    }
    return reachable
  }, [runProbe, synchronize, syncNow])

  const status: ConnectionStatus = syncing
    ? 'synchronizing'
    : !online
      ? checking
        ? 'reconnecting'
        : 'offline'
      : counts.failed > 0
        ? 'sync-failed'
        : counts.pending > 0
          ? 'pending'
          : lastOperationSyncAt
            ? 'synchronized'
            : 'online'

  const value = useMemo<OfflineContextValue>(
    () => ({
      online,
      browserOnline: browserOnlineState,
      apiReachable: apiReachableState,
      checking,
      status,
      lastSyncedAt,
      hasBackup,
      backupError,
      pendingCount: counts.pending,
      failedCount: counts.failed,
      syncError,
      lastOperationSyncAt,
      syncing,
      retryConnection,
      syncNow,
      synchronize,
      refreshOfflineState,
    }),
    [
      online,
      browserOnlineState,
      apiReachableState,
      checking,
      status,
      lastSyncedAt,
      hasBackup,
      backupError,
      counts,
      syncError,
      lastOperationSyncAt,
      syncing,
      retryConnection,
      syncNow,
      synchronize,
      refreshOfflineState,
    ],
  )

  return <OfflineContext.Provider value={value}>{children}</OfflineContext.Provider>
}

export function useOffline(): OfflineContextValue {
  const context = useContext(OfflineContext)
  if (!context) throw new Error('useOffline must be used within OfflineProvider')
  return context
}
