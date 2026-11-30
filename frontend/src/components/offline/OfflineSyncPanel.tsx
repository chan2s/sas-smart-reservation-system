import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { CheckCircle2, RefreshCw, Trash2, TriangleAlert, UploadCloud } from 'lucide-react'
import { useAuth } from '@/hooks/useAuth'
import { useOffline } from '@/hooks/useOffline'
import { useToast } from '@/components/ui/Toast'
import { formatDateTime } from '@/lib/utils'
import {
  discardOperation,
  retryFailedOperations,
  type OperationCounts,
} from '@/lib/offline/operations'
import { listOperations, listSyncLog, type OfflineOperation } from '@/lib/offline/db'

const KIND_LABEL: Record<OfflineOperation['kind'], string> = {
  'reservation.create': 'Reservation request',
  'reservation.upload_approval_letter': 'Approval letter upload',
}

/**
 * Pending-operation queue + synchronization history.
 *
 * Lives on the existing /offline page. Everything here is a LOCAL record of
 * work not yet (or not successfully) confirmed by Django — it is never
 * presented as an official reservation status.
 */
export function OfflineSyncPanel() {
  const { user } = useAuth()
  const { pendingCount, failedCount, syncing, synchronize, refreshOfflineState, lastOperationSyncAt } =
    useOffline()
  const { toast } = useToast()
  const queryClient = useQueryClient()

  const operations = useQuery({
    queryKey: ['offline-operations', user?.id ?? null, pendingCount, failedCount],
    queryFn: () => listOperations(user!.id),
    enabled: Boolean(user),
    staleTime: 0,
    retry: false,
  })

  const history = useQuery({
    queryKey: ['offline-sync-log', user?.id ?? null, lastOperationSyncAt, pendingCount, failedCount],
    queryFn: () => listSyncLog(user!.id),
    enabled: Boolean(user),
    staleTime: 0,
    retry: false,
  })

  const retry = useMutation({
    mutationFn: async () => {
      await retryFailedOperations(user!.id)
      await refreshOfflineState()
      await synchronize()
      await queryClient.invalidateQueries({ queryKey: ['offline-operations'] })
      await queryClient.invalidateQueries({ queryKey: ['offline-sync-log'] })
    },
    onSuccess: () => toast('Retrying saved changes.', 'success'),
    onError: () => toast('Could not retry the saved changes.', 'error'),
  })

  const discard = useMutation({
    mutationFn: async (operation: OfflineOperation) => {
      if (!window.confirm('Discard this saved change? It will not be sent to the server.')) return
      await discardOperation(user!.id, operation.id)
      await refreshOfflineState()
      await queryClient.invalidateQueries({ queryKey: ['offline-operations'] })
    },
    onSuccess: () => toast('Saved change discarded.', 'success'),
    onError: () => toast('Could not discard the saved change.', 'error'),
  })

  const rows = operations.data ?? []
  const counts: OperationCounts = {
    pending: rows.filter((row) => row.status === 'PENDING' || row.status === 'SYNCING').length,
    failed: rows.filter((row) => row.status === 'FAILED').length,
  }

  return (
    <section className="mt-8" aria-labelledby="sync-queue-heading">
      <div className="flex flex-col gap-2 sm:flex-row sm:items-center sm:justify-between">
        <div>
          <h2 id="sync-queue-heading" className="text-base font-semibold text-ink">
            Saved changes
          </h2>
          <p className="mt-0.5 text-sm text-body">
            Work captured without a confirmed server response. Synchronization is automatic when
            GSO RESERVE is reachable.
          </p>
        </div>
        <div className="flex shrink-0 items-center gap-2">
          {counts.failed > 0 && (
            <button
              type="button"
              onClick={() => retry.mutate()}
              disabled={syncing}
              className="inline-flex h-9 items-center gap-1.5 rounded-lg border border-line bg-surface px-3.5 text-[13px] font-medium text-ink hover:border-line-strong disabled:opacity-60"
            >
              <RefreshCw className={syncing ? 'size-3.5 animate-spin' : 'size-3.5'} aria-hidden />
              Retry failed
            </button>
          )}
          <button
            type="button"
            onClick={() => void synchronize()}
            disabled={syncing}
            className="inline-flex h-9 items-center gap-1.5 rounded-lg bg-brand px-3.5 text-[13px] font-medium text-white hover:opacity-90 disabled:opacity-60"
          >
            <RefreshCw className={syncing ? 'size-3.5 animate-spin' : 'size-3.5'} aria-hidden />
            {syncing ? 'Synchronizing…' : 'Synchronize now'}
          </button>
        </div>
      </div>

      {rows.length === 0 ? (
        <p className="mt-4 rounded-xl border border-line bg-soft p-4 text-sm text-body">
          No saved changes. Reservations created while offline appear here until the server
          confirms them.
        </p>
      ) : (
        <ul className="mt-4 space-y-3">
          {rows.map((operation) => (
            <li
              key={operation.id}
              className="card flex flex-col gap-2 p-4 sm:flex-row sm:items-center sm:justify-between"
            >
              <div className="min-w-0">
                <p className="flex items-center gap-2 text-sm font-semibold text-ink">
                  {operation.status === 'FAILED' ? (
                    <TriangleAlert className="size-4 shrink-0 text-status-rejected" aria-hidden />
                  ) : operation.status === 'SYNCED' ? (
                    <CheckCircle2 className="size-4 shrink-0 text-status-available" aria-hidden />
                  ) : (
                    <UploadCloud className="size-4 shrink-0 text-status-pending" aria-hidden />
                  )}
                  {KIND_LABEL[operation.kind]}
                </p>
                <p className="mt-0.5 text-xs text-muted">
                  Saved {formatDateTime(operation.createdAt)}
                  {' · '}
                  {operation.status === 'SYNCED'
                    ? 'Confirmed by server'
                    : operation.status === 'FAILED'
                      ? 'Rejected — review below'
                      : operation.status === 'SYNCING'
                        ? 'Sending…'
                        : 'Waiting for connection'}
                  {operation.retryCount > 0 &&
                    operation.status !== 'SYNCED' &&
                    ` · ${operation.retryCount} attempt${operation.retryCount === 1 ? '' : 's'}`}
                </p>
                {operation.lastError && operation.status !== 'SYNCED' && (
                  <p className="mt-1 text-xs text-status-rejected">{operation.lastError}</p>
                )}
              </div>
              {operation.status !== 'SYNCED' && (
                <button
                  type="button"
                  onClick={() => discard.mutate(operation)}
                  className="inline-flex shrink-0 items-center gap-1.5 self-start rounded-lg border border-line bg-surface px-2.5 py-1.5 text-xs font-medium text-body hover:border-line-strong sm:self-auto"
                >
                  <Trash2 className="size-3.5" aria-hidden />
                  Discard
                </button>
              )}
            </li>
          ))}
        </ul>
      )}

      <div className="mt-4 rounded-xl border border-line bg-soft p-4">
        <div className="flex items-center justify-between gap-3">
          <h3 className="text-sm font-semibold text-ink">Sync history</h3>
          {lastOperationSyncAt && (
            <p className="text-xs text-muted">Last confirmed {formatDateTime(lastOperationSyncAt)}</p>
          )}
        </div>
        {(history.data?.length ?? 0) === 0 ? (
          <p className="mt-2 text-xs text-body">No synchronization attempts recorded yet.</p>
        ) : (
          <ul className="mt-2 space-y-1.5">
            {history.data!.map((entry) => (
              <li key={entry.id} className="flex items-start justify-between gap-3 text-xs">
                <span className={entry.outcome === 'SYNCED' ? 'text-body' : 'text-status-rejected'}>
                  {KIND_LABEL[entry.kind]} — {entry.message}
                </span>
                <span className="shrink-0 text-muted">{formatDateTime(entry.at)}</span>
              </li>
            ))}
          </ul>
        )}
      </div>

      {pendingCount > 0 && (
        <p className="mt-3 flex items-start gap-2 text-xs text-status-pending">
          <TriangleAlert className="mt-0.5 size-3.5 shrink-0" aria-hidden />
          Signing out or clearing this browser's site data permanently removes unsynchronized changes.
        </p>
      )}
    </section>
  )
}
