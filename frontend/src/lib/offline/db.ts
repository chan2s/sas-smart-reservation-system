/**
 * IndexedDB backing store for the safe offline backup.
 *
 * Scope and safety rules (see src/lib/offline/sync.ts for what is written):
 *  - Every read is scoped to the currently authenticated user id; a mismatch
 *    returns nothing, so one account can never read another's cached data.
 *  - Auth material (tokens, OTP secrets, passwords) is never stored here.
 *  - All operations are wrapped by callers so quota/permission failures degrade
 *    to "no backup" instead of crashing the app.
 */

import { openDB, type DBSchema, type IDBPDatabase } from 'idb'

const DB_NAME = 'sas-reserve-offline'
// v2 adds the TanStack Query snapshot, the pending-operation queue, the
// synchronization log and the cached session profile. One database, one
// upgrade path — never a second offline database.
const DB_VERSION = 2

/** Minimal, non-sensitive projections (mirrors src/lib/offline/projections.ts). */
export interface OfflineFacility {
  id: number
  name: string
  facility_type_label: string
  description: string
  capacity: number
  location: string
  image: string | null
  status_label: string
  is_active: boolean
}

export interface OfflineEquipment {
  id: number
  name: string
  category_name: string
  total_quantity: number
  unit: string
  condition_label: string
  status_label: string
  storage_location: string
  image: string | null
  is_active: boolean
}

export interface OfflineReservation {
  id: number
  reservation_id: string
  event_name: string
  facility: string
  facility_id: number
  date: string
  start_time: string
  end_time: string
  status_label: string
}

interface MetaRecord {
  key: 'owner' | 'sync'
  ownerId?: number
  username?: string
  syncedAt?: string
}

/**
 * A queued write that failed (or was never attempted) while the backend was
 * unreachable. Only operations explicitly supported offline are ever queued.
 */
export type OfflineOperationKind =
  | 'reservation.create'
  | 'reservation.upload_approval_letter'

export type OfflineOperationStatus = 'PENDING' | 'SYNCING' | 'SYNCED' | 'FAILED'

export interface OfflineOperation {
  /** Unique operation id; also sent as the reservation idempotency key. */
  id: string
  ownerId: number
  kind: OfflineOperationKind
  /** Pending reservation payload or file-upload payload (Blob/File safe). */
  payload: unknown
  /** Existing record this operation targets, when applicable. */
  targetId: number | null
  status: OfflineOperationStatus
  createdAt: string
  updatedAt: string
  retryCount: number
  lastError: string | null
  /** Backend response summary, kept only for the local sync history UI. */
  result: unknown
  syncedAt: string | null
}

export interface OfflineSyncLogEntry {
  id?: number
  ownerId: number
  operationId: string
  kind: OfflineOperationKind
  outcome: 'SYNCED' | 'FAILED'
  message: string
  at: string
}

export interface PersistedQuerySnapshot {
  key: 'current'
  ownerId: number
  savedAt: string
  state: unknown
}

export interface CachedSessionUser {
  key: 'user'
  user: unknown
  savedAt: string
}

export interface BackupMeta {
  ownerId: number | null
  username: string
  syncedAt: string | null
}

interface OfflineSchema extends DBSchema {
  facilities: { key: number; value: OfflineFacility }
  equipment: { key: number; value: OfflineEquipment }
  reservations: { key: number; value: OfflineReservation }
  meta: { key: MetaRecord['key']; value: MetaRecord }
  queryCache: { key: string; value: PersistedQuerySnapshot }
  operations: {
    key: string
    value: OfflineOperation
    indexes: { 'by-owner': number; 'by-status': string }
  }
  syncLog: {
    key: number
    value: OfflineSyncLogEntry
    indexes: { 'by-owner': number }
  }
  session: { key: string; value: CachedSessionUser }
}

let dbPromise: Promise<IDBPDatabase<OfflineSchema>> | null = null

function getDb(): Promise<IDBPDatabase<OfflineSchema>> {
  if (!dbPromise) {
    dbPromise = openDB<OfflineSchema>(DB_NAME, DB_VERSION, {
      upgrade(db) {
        if (!db.objectStoreNames.contains('facilities')) {
          db.createObjectStore('facilities', { keyPath: 'id' })
        }
        if (!db.objectStoreNames.contains('equipment')) {
          db.createObjectStore('equipment', { keyPath: 'id' })
        }
        if (!db.objectStoreNames.contains('reservations')) {
          db.createObjectStore('reservations', { keyPath: 'id' })
        }
        if (!db.objectStoreNames.contains('meta')) {
          db.createObjectStore('meta', { keyPath: 'key' })
        }
        if (!db.objectStoreNames.contains('queryCache')) {
          db.createObjectStore('queryCache', { keyPath: 'key' })
        }
        if (!db.objectStoreNames.contains('operations')) {
          const store = db.createObjectStore('operations', { keyPath: 'id' })
          store.createIndex('by-owner', 'ownerId')
          store.createIndex('by-status', 'status')
        }
        if (!db.objectStoreNames.contains('syncLog')) {
          const store = db.createObjectStore('syncLog', {
            keyPath: 'id',
            autoIncrement: true,
          })
          store.createIndex('by-owner', 'ownerId')
        }
        if (!db.objectStoreNames.contains('session')) {
          db.createObjectStore('session', { keyPath: 'key' })
        }
      },
    })
  }
  return dbPromise
}

/** True when IndexedDB exists (it does not in some private/embedded contexts). */
export function isStorageSupported(): boolean {
  return typeof indexedDB !== 'undefined'
}

/**
 * Persist a complete snapshot atomically, with its owner and timestamp. The
 * three data stores are replaced (not appended) so a backup always reflects the
 * last successful sync.
 */
export async function writeBackup(input: {
  ownerId: number
  username: string
  syncedAt: string
  facilities: OfflineFacility[]
  equipment: OfflineEquipment[]
  reservations: OfflineReservation[]
}): Promise<void> {
  const db = await getDb()
  const tx = db.transaction(['facilities', 'equipment', 'reservations', 'meta'], 'readwrite')
  await Promise.all([
    tx.objectStore('facilities').clear(),
    tx.objectStore('equipment').clear(),
    tx.objectStore('reservations').clear(),
  ])
  for (const facility of input.facilities) {
    void tx.objectStore('facilities').put(facility)
  }
  for (const item of input.equipment) {
    void tx.objectStore('equipment').put(item)
  }
  for (const reservation of input.reservations) {
    void tx.objectStore('reservations').put(reservation)
  }
  void tx.objectStore('meta').put({
    key: 'owner',
    ownerId: input.ownerId,
    username: input.username,
  })
  void tx.objectStore('meta').put({ key: 'sync', syncedAt: input.syncedAt })
  await tx.done
}

async function readMeta(): Promise<BackupMeta> {
  const db = await getDb()
  const [owner, sync] = await Promise.all([
    db.get('meta', 'owner'),
    db.get('meta', 'sync'),
  ])
  return {
    ownerId: owner?.ownerId ?? null,
    username: owner?.username ?? '',
    syncedAt: sync?.syncedAt ?? null,
  }
}

/** Owner/timestamp of the current backup, or nulls when none exists. */
export async function getBackupMeta(): Promise<BackupMeta> {
  return readMeta()
}

/**
 * Read a store, but only when it belongs to `ownerId`. A different (or absent)
 * owner yields an empty list — cached data is never shown across accounts.
 */
async function readOwned<T>(
  store: 'facilities' | 'equipment' | 'reservations',
  ownerId: number,
): Promise<T[]> {
  const meta = await readMeta()
  if (meta.ownerId !== ownerId) return []
  const db = await getDb()
  const rows = await db.getAll(store)
  return rows as unknown as T[]
}

export function readFacilities(ownerId: number): Promise<OfflineFacility[]> {
  return readOwned<OfflineFacility>('facilities', ownerId)
}

export function readEquipment(ownerId: number): Promise<OfflineEquipment[]> {
  return readOwned<OfflineEquipment>('equipment', ownerId)
}

export function readReservations(ownerId: number): Promise<OfflineReservation[]> {
  return readOwned<OfflineReservation>('reservations', ownerId)
}

/** Remove every cached record. Used on logout / account change. */
export async function clearBackup(): Promise<void> {
  const db = await getDb()
  const tx = db.transaction(['facilities', 'equipment', 'reservations', 'meta'], 'readwrite')
  await Promise.all([
    tx.objectStore('facilities').clear(),
    tx.objectStore('equipment').clear(),
    tx.objectStore('reservations').clear(),
    tx.objectStore('meta').clear(),
  ])
  await tx.done
}

// ---------------------------------------------------------------------------
// Persisted TanStack Query snapshot
// ---------------------------------------------------------------------------

const QUERY_CACHE_KEY = 'current'

/** Read the persisted query snapshot (owner check is the caller's job). */
export async function readQuerySnapshot(): Promise<PersistedQuerySnapshot | null> {
  const db = await getDb()
  return (await db.get('queryCache', QUERY_CACHE_KEY)) ?? null
}

export async function writeQuerySnapshot(
  ownerId: number,
  state: unknown,
  savedAt = new Date().toISOString(),
): Promise<void> {
  const db = await getDb()
  await db.put('queryCache', {
    key: QUERY_CACHE_KEY,
    ownerId,
    savedAt,
    state,
  })
}

export async function clearQuerySnapshot(): Promise<void> {
  const db = await getDb()
  await db.delete('queryCache', QUERY_CACHE_KEY)
}

// ---------------------------------------------------------------------------
// Cached session profile (never authentication tokens)
// ---------------------------------------------------------------------------

/** Store the non-sensitive profile needed to render the shell while offline. */
export async function writeCachedUser(user: unknown): Promise<void> {
  const db = await getDb()
  await db.put('session', {
    key: 'user',
    user,
    savedAt: new Date().toISOString(),
  })
}

export async function readCachedUser<T>(): Promise<T | null> {
  const db = await getDb()
  const row = await db.get('session', 'user')
  return (row?.user as T | undefined) ?? null
}

export async function clearCachedUser(): Promise<void> {
  const db = await getDb()
  await db.delete('session', 'user')
}

// ---------------------------------------------------------------------------
// Pending operation queue
// ---------------------------------------------------------------------------

/** Add an operation to the durable queue. */
export async function putOperation(operation: OfflineOperation): Promise<void> {
  const db = await getDb()
  await db.put('operations', operation)
}

export async function getOperation(id: string): Promise<OfflineOperation | null> {
  const db = await getDb()
  return (await db.get('operations', id)) ?? null
}

/** Every operation belonging to one account, oldest first. */
export async function listOperations(ownerId: number): Promise<OfflineOperation[]> {
  const db = await getDb()
  const rows = await db.getAllFromIndex('operations', 'by-owner', ownerId)
  return rows.sort((a, b) => a.createdAt.localeCompare(b.createdAt))
}

/** Operations still awaiting a backend confirmation, oldest first. */
export async function listPendingOperations(ownerId: number): Promise<OfflineOperation[]> {
  const rows = await listOperations(ownerId)
  return rows.filter((row) => row.status === 'PENDING' || row.status === 'SYNCING')
}

export async function updateOperation(
  id: string,
  patch: Partial<Omit<OfflineOperation, 'id' | 'ownerId' | 'kind' | 'createdAt'>>,
): Promise<OfflineOperation | null> {
  const db = await getDb()
  const current = await db.get('operations', id)
  if (!current) return null
  const next: OfflineOperation = {
    ...current,
    ...patch,
    updatedAt: new Date().toISOString(),
  }
  await db.put('operations', next)
  return next
}

export async function deleteOperation(id: string): Promise<void> {
  const db = await getDb()
  await db.delete('operations', id)
}

/** Remove every operation for one account (logout / account switch). */
export async function clearOperations(ownerId?: number): Promise<void> {
  const db = await getDb()
  if (ownerId === undefined) {
    await db.clear('operations')
    return
  }
  const keys = await db.getAllKeysFromIndex('operations', 'by-owner', ownerId)
  const tx = db.transaction('operations', 'readwrite')
  await Promise.all(keys.map((key) => tx.store.delete(key)))
  await tx.done
}

// ---------------------------------------------------------------------------
// Synchronization log
// ---------------------------------------------------------------------------

export async function appendSyncLog(
  entry: Omit<OfflineSyncLogEntry, 'id'>,
): Promise<void> {
  const db = await getDb()
  await db.add('syncLog', entry)
}

/** Newest-first history for one account (bounded for the UI). */
export async function listSyncLog(
  ownerId: number,
  limit = 25,
): Promise<OfflineSyncLogEntry[]> {
  const db = await getDb()
  const rows = await db.getAllFromIndex('syncLog', 'by-owner', ownerId)
  return rows.sort((a, b) => b.at.localeCompare(a.at)).slice(0, limit)
}

/**
 * Security boundary: remove everything this database holds. Used on logout,
 * on account switch, and when a restored snapshot belongs to another account.
 */
export async function clearAllOfflineData(): Promise<void> {
  const db = await getDb()
  const stores = [
    'facilities',
    'equipment',
    'reservations',
    'meta',
    'queryCache',
    'operations',
    'syncLog',
    'session',
  ] as const
  const tx = db.transaction(stores, 'readwrite')
  await Promise.all(stores.map((store) => tx.objectStore(store).clear()))
  await tx.done
}
