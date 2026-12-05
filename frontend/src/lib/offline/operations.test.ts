import 'fake-indexeddb/auto'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { ApiError, endpoints } from '@/lib/api'
import {
  clearAllOfflineData,
  listOperations,
  listPendingOperations,
} from './db'
import {
  enqueueReservationCreate,
  getOperationCounts,
  retryFailedOperations,
  syncPendingOperations,
} from './operations'

const payload = {
  facility_id: 1,
  date: '2026-12-01',
  start_time: '09:00',
  end_time: '11:00',
  event_name: 'Offline Event',
  event_type: 'MEETING' as const,
  organization: 'GSU',
  purpose: 'Test',
  description: '',
  expected_participants: 10,
  contact_person: 'Test User',
  special_requirements: '',
  notes: '',
  items: [],
}

beforeEach(async () => {
  await clearAllOfflineData()
})

afterEach(async () => {
  vi.restoreAllMocks()
  await clearAllOfflineData()
})

describe('offline operation queue', () => {
  it('persists a reservation create and marks it synchronized only after the backend confirms', async () => {
    const create = vi
      .spyOn(endpoints, 'createReservation')
      .mockResolvedValue({ id: 42, reservation_id: 'RES-42', status: 'PENDING' } as never)

    const operation = await enqueueReservationCreate(7, payload)
    expect(await getOperationCounts(7)).toEqual({ pending: 1, failed: 0 })

    const summary = await syncPendingOperations(7)

    expect(summary).toMatchObject({ synced: 1, failed: 0, remaining: 0 })
    expect(create).toHaveBeenCalledTimes(1)
    const sent = create.mock.calls[0][0] as unknown as Record<string, unknown>
    expect(sent.client_request_id).toBe(operation.id)
    expect(sent.offline_queued).toBe(true)

    const [row] = await listOperations(7)
    expect(row.status).toBe('SYNCED')
    expect(row.retryCount).toBe(1)

    // A second run has nothing to send — no duplicate submission.
    await syncPendingOperations(7)
    expect(create).toHaveBeenCalledTimes(1)
  })

  it('keeps a rejected operation for review instead of discarding it', async () => {
    vi.spyOn(endpoints, 'createReservation').mockRejectedValue(
      new ApiError(409, 'Resource conflict detected', { detail: 'conflict' }),
    )

    await enqueueReservationCreate(7, payload)
    const summary = await syncPendingOperations(7)

    expect(summary).toMatchObject({ synced: 0, failed: 1, remaining: 0 })
    expect(await getOperationCounts(7)).toEqual({ pending: 0, failed: 1 })

    await retryFailedOperations(7)
    expect(await getOperationCounts(7)).toEqual({ pending: 1, failed: 0 })
  })

  it('isolates queued operations by account', async () => {
    await enqueueReservationCreate(7, payload)
    expect(await listPendingOperations(8)).toHaveLength(0)
    expect(await listPendingOperations(7)).toHaveLength(1)
  })
})
