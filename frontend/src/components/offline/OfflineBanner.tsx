import { Link } from 'react-router-dom'
import { CloudOff, Database, RefreshCw, TriangleAlert, WifiOff } from 'lucide-react'
import { useOffline } from '@/hooks/useOffline'
import { formatDateTime } from '@/lib/utils'
import { cn } from '@/lib/utils'

/**
 * Persistent, unobtrusive connectivity + synchronization banner.
 *
 * Rendered once in the app (never per-route) so it cannot duplicate as the user
 * navigates. It is intentionally informational: cached pages stay usable, but
 * every server-dependent write is either queued explicitly or refused.
 *
 * It is hidden only when the backend is reachable AND there is no queued,
 * failed, or recently synchronized work — i.e. when there is nothing to say.
 */
export function OfflineBanner() {
  const {
    online,
    browserOnline,
    checking,
    status,
    lastSyncedAt,
    hasBackup,
    backupError,
    pendingCount,
    failedCount,
    syncError,
    syncing,
    retryConnection,
    synchronize,
  } = useOffline()

  const hasSyncWork = pendingCount > 0 || failedCount > 0 || syncing
  if (online && !hasSyncWork && !syncError) return null

  const heading = !online
    ? browserOnline
      ? "Can't reach GSO RESERVE — showing saved information."
      : "You're offline — showing saved information."
    : syncing
      ? 'Synchronizing saved changes with GSO RESERVE…'
      : failedCount > 0
        ? `${failedCount} saved change${failedCount === 1 ? '' : 's'} could not be synchronized.`
        : `${pendingCount} saved change${pendingCount === 1 ? '' : 's'} waiting to synchronize.`

  const backupLabel =
    hasBackup && lastSyncedAt
      ? `Local backup · Updated ${formatDateTime(lastSyncedAt)}`
      : 'No saved information on this device yet.'

  const tone = !online || failedCount > 0 ? 'warning' : 'info'

  return (
    <div
      role="status"
      aria-live="polite"
      className={cn(
        'border-b',
        tone === 'warning'
          ? 'border-status-pending/30 bg-status-pending-bg'
          : 'border-brand/20 bg-brand-soft',
      )}
    >
      <div className="mx-auto flex w-full max-w-[1440px] flex-col gap-2 px-4 py-2.5 sm:flex-row sm:items-center sm:gap-4 sm:px-6 lg:px-10">
        <div className="flex min-w-0 items-start gap-2.5 sm:items-center">
          <span
            className={cn(
              'mt-0.5 flex size-7 shrink-0 items-center justify-center rounded-full sm:mt-0',
              tone === 'warning'
                ? 'bg-status-pending/15 text-status-pending'
                : 'bg-brand/10 text-brand',
            )}
          >
            {!online ? (
              browserOnline ? (
                <CloudOff className="size-4" />
              ) : (
                <WifiOff className="size-4" />
              )
            ) : failedCount > 0 ? (
              <TriangleAlert className="size-4" />
            ) : (
              <RefreshCw className={syncing ? 'size-4 animate-spin' : 'size-4'} />
            )}
          </span>
          <div className="min-w-0">
            <p className="text-[13.5px] font-semibold text-ink">{heading}</p>
            <p className="flex items-center gap-1.5 text-xs text-body">
              <Database className="size-3.5 shrink-0 text-muted" aria-hidden />
              <span className="truncate">
                {status === 'synchronized'
                  ? 'All saved changes are confirmed by the server.'
                  : backupLabel}
              </span>
            </p>
            {(syncError || backupError) && (
              <p className="mt-0.5 text-xs text-status-rejected">
                {syncError ?? `Backup not updated: ${backupError}`}
              </p>
            )}
          </div>
        </div>

        <div className="flex shrink-0 items-center gap-2 sm:ml-auto">
          <Link
            to="/offline"
            className="inline-flex h-8 items-center rounded-lg border border-line bg-surface px-3 text-[13px] font-medium text-ink transition-colors hover:border-line-strong"
          >
            {pendingCount > 0 || failedCount > 0 ? 'Sync details' : 'View saved info'}
          </Link>
          <button
            type="button"
            onClick={() => void (online ? synchronize() : retryConnection())}
            disabled={checking || syncing}
            className="inline-flex h-8 items-center gap-1.5 rounded-lg bg-brand px-3 text-[13px] font-medium text-white transition-opacity hover:opacity-90 disabled:opacity-60"
          >
            <RefreshCw
              className={checking || syncing ? 'size-3.5 animate-spin' : 'size-3.5'}
              aria-hidden
            />
            {syncing ? 'Synchronizing…' : checking ? 'Checking…' : online ? 'Sync now' : 'Retry'}
          </button>
        </div>
      </div>
    </div>
  )
}
