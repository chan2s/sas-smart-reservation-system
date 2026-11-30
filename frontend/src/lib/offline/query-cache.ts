/**
 * Persistent TanStack Query cache (IndexedDB).
 *
 * The offline layer does NOT implement a second data cache: every read path in
 * the app already goes through React Query, so persisting its dehydrated state
 * is what lets pages show the data they last fetched after a browser refresh —
 * even when the Django server is down.
 *
 * Safety rules:
 *  - only successful queries with data are persisted (never failed, pending, or
 *    partially loaded requests);
 *  - the snapshot carries the owning account id, and the auth provider clears
 *    it when a different account signs in;
 *  - entries older than {@link QUERY_CACHE_MAX_AGE_MS} are discarded on boot so
 *    a device that was offline for weeks cannot present ancient data as
 *    current.
 */

import { dehydrate, hydrate, type QueryClient } from '@tanstack/react-query'
import {
  clearQuerySnapshot,
  readQuerySnapshot,
  writeQuerySnapshot,
} from './db'

/** Drop a snapshot older than this when the application starts. */
export const QUERY_CACHE_MAX_AGE_MS = 7 * 24 * 60 * 60 * 1000

const PERSIST_DEBOUNCE_MS = 1200

let ownerId: number | null = null
let unsubscribe: (() => void) | null = null
let timer: number | null = null
let clientRef: QueryClient | null = null

function writeNow(): void {
  if (!clientRef || ownerId == null) return
  let state: unknown
  try {
    state = dehydrate(clientRef, {
      // Persist only complete, successful server data. An error leaves the
      // previous snapshot on disk untouched instead of erasing it.
      shouldDehydrateQuery: (query) =>
        query.state.status === 'success' && query.state.data !== undefined,
      // Mutation variables/results can contain contact details or files and
      // are never needed to render a cached page.
      shouldDehydrateMutation: () => false,
    })
  } catch {
    return
  }
  void writeQuerySnapshot(ownerId, state).catch(() => {
    /* storage full/unavailable — the in-memory cache still works */
  })
}

function schedulePersist(): void {
  if (timer != null) window.clearTimeout(timer)
  timer = window.setTimeout(() => {
    timer = null
    writeNow()
  }, PERSIST_DEBOUNCE_MS)
}

/**
 * Restore the previous snapshot into `client` and start persisting updates for
 * `ownerId`. Returns the restored snapshot metadata, or null when there was
 * nothing safe to restore.
 */
export async function restorePersistedQueryCache(
  client: QueryClient,
): Promise<{ ownerId: number; savedAt: string } | null> {
  clientRef = client
  const snapshot = await readQuerySnapshot().catch(() => null)
  if (!snapshot) return null

  const age = Date.now() - new Date(snapshot.savedAt).getTime()
  if (!Number.isFinite(age) || age < 0 || age > QUERY_CACHE_MAX_AGE_MS) {
    await clearQuerySnapshot().catch(() => {})
    return null
  }

  try {
    hydrate(client, snapshot.state as Parameters<typeof hydrate>[1])
  } catch {
    // Corrupt/older-format snapshot: discard it rather than crash the app.
    await clearQuerySnapshot().catch(() => {})
    return null
  }

  ownerId = snapshot.ownerId
  startPersistence()
  return { ownerId: snapshot.ownerId, savedAt: snapshot.savedAt }
}

/**
 * Point persistence at the signed-in account. Calling it with a different
 * owner discards the previous snapshot (account switch).
 */
export async function setQueryCacheOwner(nextOwnerId: number | null): Promise<void> {
  if (ownerId === nextOwnerId) {
    if (nextOwnerId != null) {
      startPersistence()
      return
    }
    // Already ownerless, but a restored snapshot may still exist on disk.
    await clearQuerySnapshot().catch(() => {})
    return
  }
  stopPersistence()
  ownerId = nextOwnerId
  if (nextOwnerId == null) {
    await clearQuerySnapshot().catch(() => {})
    return
  }
  startPersistence()
  schedulePersist()
}

/** Owner id recorded in the persisted snapshot (null if none). */
export function getQueryCacheOwner(): number | null {
  return ownerId
}

function startPersistence(): void {
  if (!clientRef || ownerId == null || unsubscribe) return
  unsubscribe = clientRef.getQueryCache().subscribe(() => {
    schedulePersist()
  })
}

function stopPersistence(): void {
  unsubscribe?.()
  unsubscribe = null
  if (timer != null) {
    window.clearTimeout(timer)
    timer = null
  }
}

/** Stop persisting and remove the snapshot (logout / account change). */
export async function clearPersistedQueryCache(): Promise<void> {
  stopPersistence()
  ownerId = null
  await clearQuerySnapshot().catch(() => {})
}

/** Flush immediately (used before logout / when the tab is hidden). */
export function flushPersistedQueryCache(): void {
  if (timer != null) {
    window.clearTimeout(timer)
    timer = null
  }
  writeNow()
}
