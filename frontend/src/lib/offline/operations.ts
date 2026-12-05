/**
 * Durable offline operation queue + synchronization dispatcher.
 *
 * Only operations whose backend contract is safe to replay are queued. Django
 * remains the authority: a queued reservation is submitted through the normal
 * create endpoint, so it is revalidated for availability, starts PENDING, and
 * receives a real reservation id only after the server accepted it.
 *
 * Idempotency: the queue operation id is sent as `client_request_id`. The
 * backend stores it under a unique constraint, so a retry caused by a lost
 * response returns the reservation created the first time instead of creating a
 * duplicate (see backend/reservations/views.py).
 */

import { ApiError, endpoints, type CreateReservationPayload } from '@/lib/api'
import {
  appendSyncLog,
  deleteOperation,
  listPendingOperations,
  listOperations,
  putOperation,
  updateOperation,
  type OfflineOperation,
  type OfflineOperationKind,
} from './db'
import { browserOnline } from './connectivity'

export interface ReservationCreatePayload {
  /** The normal reservation payload; the idempotency key is added here. */
  reservation: CreateReservationPayload
}

export interface ApprovalLetterUploadPayload {
  file: Blob
  fileName: string
}

type QueuePayload = ReservationCreatePayload | ApprovalLetterUploadPayload

function newOperationId(): string {
  if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') {
    return crypto.randomUUID()
  }
  return `offline-${Date.now()}-${Math.random().toString(36).slice(2, 10)}`
}

async function enqueue(input: {
  ownerId: number
  kind: OfflineOperationKind
  payload: QueuePayload
  targetId?: number | null
}): Promise<OfflineOperation> {
  const now = new Date().toISOString()
  const operation: OfflineOperation = {
    id: newOperationId(),
    ownerId: input.ownerId,
    kind: input.kind,
    payload: input.payload,
    targetId: input.targetId ?? null,
    status: 'PENDING',
    createdAt: now,
    updatedAt: now,
    retryCount: 0,
    lastError: null,
    result: null,
    syncedAt: null,
  }
  await putOperation(operation)
  return operation
}

/**
 * Queue a reservation created while the backend was unreachable.
 *
 * The payload is marked `offline_queued` so Django never auto-approves it and
 * revalidates availability on synchronization. Its local status is "pending
 * synchronization" — it is NOT an official reservation.
 */
export function enqueueReservationCreate(
  ownerId: number,
  reservation: CreateReservationPayload,
): Promise<OfflineOperation> {
  return enqueue({
    ownerId,
    kind: 'reservation.create',
    payload: { reservation },
  })
}

/** Queue an approval-letter file for a reservation that already exists. */
export function enqueueApprovalLetterUpload(
  ownerId: number,
  reservationId: number,
  file: Blob,
  fileName: string,
): Promise<OfflineOperation> {
  return enqueue({
    ownerId,
    kind: 'reservation.upload_approval_letter',
    targetId: reservationId,
    payload: { file, fileName },
  })
}

export async function getPendingOperationCount(ownerId: number): Promise<number> {
  return (await listPendingOperations(ownerId)).length
}

export interface OperationCounts {
  pending: number
  failed: number
}

/** Counts for the connection/sync indicator. */
export async function getOperationCounts(ownerId: number): Promise<OperationCounts> {
  const rows = await listOperations(ownerId)
  return {
    pending: rows.filter((row) => row.status === 'PENDING' || row.status === 'SYNCING').length,
    failed: rows.filter((row) => row.status === 'FAILED').length,
  }
}

export interface OperationSyncSummary {
  synced: number
  failed: number
  remaining: number
  /** True when the run stopped because the backend was unreachable. */
  offline: boolean
}

let inFlight: Promise<OperationSyncSummary> | null = null
let inFlightUserId: number | null = null

/**
 * Process queued operations in creation order. Coalesces concurrent triggers
 * so a burst of connectivity events can never submit an operation twice.
 */
export function syncPendingOperations(
  ownerId: number,
): Promise<OperationSyncSummary> {
  if (inFlight && inFlightUserId === ownerId) return inFlight
  inFlightUserId = ownerId
  inFlight = runSync(ownerId).finally(() => {
    inFlight = null
    inFlightUserId = null
  })
  return inFlight
}

async function runSync(ownerId: number): Promise<OperationSyncSummary> {
  const summary: OperationSyncSummary = {
    synced: 0,
    failed: 0,
    remaining: 0,
    offline: false,
  }

  if (typeof navigator !== 'undefined' && navigator.onLine === false) {
    summary.offline = true
    summary.remaining = (await listPendingOperations(ownerId)).length
    return summary
  }

  const pending = await listPendingOperations(ownerId)

  for (const operation of pending) {
    // A previous run may have been interrupted mid-request (tab closed). Such a
    // row is safe to retry because every supported operation is idempotent.
    if (operation.status === 'SYNCING') {
      await updateOperation(operation.id, { status: 'PENDING' })
    }

    // Stop as soon as the backend stops answering: later operations would just
    // burn retries in the same outage.
    if (!browserOnline()) {
      summary.offline = true
      break
    }

    await updateOperation(operation.id, {
      status: 'SYNCING',
      retryCount: operation.retryCount + 1,
    })

    try {
      const result = await submitOperation(operation)
      const at = new Date().toISOString()
      await updateOperation(operation.id, {
        status: 'SYNCED',
        syncedAt: at,
        lastError: null,
        result: summarizeResult(operation.kind, result),
      })
      await appendSyncLog({
        ownerId,
        operationId: operation.id,
        kind: operation.kind,
        outcome: 'SYNCED',
        message:
          operation.kind === 'reservation.create'
            ? 'Reservation submitted to GSU RESERVE.'
            : 'Approval letter uploaded.',
        at,
      })
      summary.synced += 1
    } catch (error) {
      const message = describeError(error)
      const at = new Date().toISOString()

      if (isBackendUnavailable(error)) {
        // Transient: keep the operation pending and stop this run. Nothing is
        // discarded, and the next connectivity trigger retries it.
        await updateOperation(operation.id, {
          status: 'PENDING',
          lastError: message,
        })
        summary.offline = true
        break
      }

      // A definitive rejection (validation, conflict, permission) must not be
      // retried blindly; keep the row so the user can see and resolve it.
      await updateOperation(operation.id, {
        status: 'FAILED',
        lastError: message,
      })
      await appendSyncLog({
        ownerId,
        operationId: operation.id,
        kind: operation.kind,
        outcome: 'FAILED',
        message,
        at,
      })
      summary.failed += 1

      // Authentication/session problems invalidate the whole run.
      if (error instanceof ApiError && (error.status === 401 || error.status === 403)) {
        break
      }
    }
  }

  const remaining = await listPendingOperations(ownerId)
  summary.remaining = remaining.length
  return summary
}

async function submitOperation(operation: OfflineOperation): Promise<unknown> {
  if (operation.kind === 'reservation.create') {
    const payload = operation.payload as ReservationCreatePayload
    const reservation = { ...payload.reservation }
    // IndexedDB preserves a File, but a binary that lost its name must be
    // re-wrapped so the multipart upload still has a usable filename.
    const letter = reservation.approval_letter_image as Blob | File | undefined
    if (letter && !(letter instanceof File)) {
      reservation.approval_letter_image = new File([letter], 'approval-letter', {
        type: letter.type || 'application/octet-stream',
      })
    }
    return endpoints.createReservation({
      ...reservation,
      client_request_id: operation.id,
      offline_queued: true,
    })
  }

  if (operation.kind === 'reservation.upload_approval_letter') {
    if (operation.targetId == null) {
      throw new Error('The queued approval letter has no reservation to attach to.')
    }
    const payload = operation.payload as ApprovalLetterUploadPayload
    const file =
      payload.file instanceof File
        ? payload.file
        : new File([payload.file], payload.fileName || 'approval-letter', {
            type: payload.file.type || 'application/octet-stream',
          })
    return endpoints.uploadApprovalLetterImage(operation.targetId, file)
  }

  throw new Error(`Unsupported offline operation: ${operation.kind}`)
}

/** Keep only a compact, non-sensitive summary of the server response. */
function summarizeResult(kind: OfflineOperationKind, result: unknown): unknown {
  if (!result || typeof result !== 'object') return null
  const row = result as Record<string, unknown>
  if (kind === 'reservation.create') {
    return {
      id: row.id ?? null,
      reservation_id: row.reservation_id ?? null,
      status: row.status ?? null,
    }
  }
  return { id: row.id ?? null }
}

function describeError(error: unknown): string {
  if (error instanceof ApiError) {
    const data = error.data as { detail?: unknown } | null
    if (data && typeof data.detail === 'string' && data.detail.trim()) {
      return data.detail
    }
    return error.message || `The server rejected the request (${error.status}).`
  }
  if (error instanceof Error) return error.message
  return String(error)
}

/**
 * A transport failure (no HTTP answer) or a 5xx means "try again later". A
 * 4xx is a definitive rejection.
 */
function isBackendUnavailable(error: unknown): boolean {
  if (error instanceof ApiError) return error.status >= 500
  return true
}

/** Retry every failed operation now (user action in the sync details view). */
export async function retryFailedOperations(ownerId: number): Promise<void> {
  const rows = await listOperations(ownerId)
  for (const row of rows) {
    if (row.status === 'FAILED') {
      await updateOperation(row.id, { status: 'PENDING', lastError: null })
    }
  }
}

/** Discard one queued/failed operation that the user explicitly removes. */
export async function discardOperation(ownerId: number, id: string): Promise<void> {
  const row = await listOperations(ownerId).then((rows) =>
    rows.find((item) => item.id === id),
  )
  if (row) await deleteOperation(id)
}
