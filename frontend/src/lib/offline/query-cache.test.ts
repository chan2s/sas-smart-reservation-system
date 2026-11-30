import 'fake-indexeddb/auto'
import { afterEach, describe, expect, it } from 'vitest'
import { QueryClient } from '@tanstack/react-query'
import {
  clearAllOfflineData,
  readQuerySnapshot,
  writeQuerySnapshot,
} from './db'
import {
  QUERY_CACHE_MAX_AGE_MS,
  clearPersistedQueryCache,
  flushPersistedQueryCache,
  restorePersistedQueryCache,
  setQueryCacheOwner,
} from './query-cache'

function makeClient() {
  return new QueryClient({
    defaultOptions: { queries: { retry: false, gcTime: Infinity } },
  })
}

afterEach(async () => {
  await clearPersistedQueryCache()
  await clearAllOfflineData()
})

describe('persisted query cache', () => {
  it('restores successfully fetched data into a fresh client', async () => {
    const first = makeClient()
    await restorePersistedQueryCache(first)
    await setQueryCacheOwner(7)
    first.setQueryData(['facilities', undefined], [{ id: 1, name: 'AVR' }])
    flushPersistedQueryCache()

    const snapshot = await readQuerySnapshot()
    expect(snapshot?.ownerId).toBe(7)

    const second = makeClient()
    expect(await restorePersistedQueryCache(second)).toMatchObject({ ownerId: 7 })
    expect(second.getQueryData(['facilities', undefined])).toEqual([
      { id: 1, name: 'AVR' },
    ])
  })

  it('discards a snapshot older than the retention window', async () => {
    await writeQuerySnapshot(
      7,
      { mutations: [], queries: [] },
      new Date(Date.now() - QUERY_CACHE_MAX_AGE_MS - 1_000).toISOString(),
    )

    expect(await restorePersistedQueryCache(makeClient())).toBeNull()
    expect(await readQuerySnapshot()).toBeNull()
  })

  it('clears the snapshot when the owner is cleared', async () => {
    await writeQuerySnapshot(7, { mutations: [], queries: [] })
    await setQueryCacheOwner(null)
    expect(await readQuerySnapshot()).toBeNull()
  })
})
