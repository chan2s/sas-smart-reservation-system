import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useState,
  type ReactNode,
} from 'react'
import { useQueryClient } from '@tanstack/react-query'
import { api, ApiError, consumeOAuthFragment, tokenStore } from '@/lib/api'
import { clearAllOfflineData, getBackupMeta, readCachedUser, writeCachedUser } from '@/lib/offline/db'
import {
  clearPersistedQueryCache,
  getQueryCacheOwner,
  setQueryCacheOwner,
} from '@/lib/offline/query-cache'
import type { User } from '@/lib/types'

/** Remove every cached record; never let a storage failure escape. */
function wipeOfflineData(): void {
  void clearAllOfflineData().catch(() => {
    /* storage unavailable — nothing to clear */
  })
}

/**
 * A 401/403 means the session is genuinely gone. A transport failure (Django
 * down, offline) must NOT log the user out: that is exactly the situation the
 * offline layer exists for, and the cached profile keeps the shell usable.
 */
function isSessionRejected(error: unknown): boolean {
  return error instanceof ApiError && (error.status === 401 || error.status === 403)
}

interface AuthContextValue {
  user: User | null
  loading: boolean
  login: (username: string, password: string) => Promise<User>
  logout: () => void
  updateUser: (user: User) => void
  isStaff: boolean
  /**
   * True while the signed-in account has not been approved by an
   * administrator: the interface must hide/disable every state-changing
   * action. Backend enforcement is authoritative — this only shapes the UI.
   */
  isViewOnly: boolean
}

const AuthContext = createContext<AuthContextValue | null>(null)

export function AuthProvider({ children }: { children: ReactNode }) {
  const [user, setUser] = useState<User | null>(null)
  const [loading, setLoading] = useState(true)
  const queryClient = useQueryClient()

  /**
   * Bind the cache stores to the account that just authenticated. If a
   * snapshot/backup from a different account survived a crash or a forced
   * sign-in, it is discarded before this user sees anything.
   */
  const adoptUser = useCallback(
    async (next: User) => {
      const snapshotOwner = getQueryCacheOwner()
      if (snapshotOwner != null && snapshotOwner !== next.id) {
        queryClient.clear()
      }
      const backup = await getBackupMeta().catch(() => null)
      if (backup?.ownerId != null && backup.ownerId !== next.id) {
        // The backup is replaced by the next successful sync, but it must not
        // be readable in the meantime.
        wipeOfflineData()
      }
      await setQueryCacheOwner(next.id)
      void writeCachedUser(next).catch(() => {
        /* storage unavailable — offline boot simply won't have a profile */
      })
    },
    [queryClient],
  )

  useEffect(() => {
    let cancelled = false
    async function bootstrap() {
      // Google OAuth returns to /auth/callback with the JWT pair in the URL
      // fragment — consume it before anything else.
      const fromOAuth = consumeOAuthFragment()
      if (!fromOAuth && !tokenStore.access) {
        setLoading(false)
        return
      }
      try {
        const me = await api.me()
        if (cancelled) return
        await adoptUser(me)
        if (!cancelled) setUser(me)
      } catch (error) {
        if (cancelled) return
        if (isSessionRejected(error)) {
          tokenStore.clear()
          queryClient.clear()
          wipeOfflineData()
          void clearPersistedQueryCache()
        } else {
          // Backend unreachable: restore the last signed-in profile from the
          // cached session snapshot. Tokens are kept so reconnection recovers
          // the session without a new login.
          const cached = await readCachedUser<User>().catch(() => null)
          if (cached && !cancelled) {
            const snapshotOwner = getQueryCacheOwner()
            if (snapshotOwner != null && snapshotOwner !== cached.id) {
              // The restored query snapshot belongs to someone else. Drop it
              // rather than render another account's data.
              queryClient.clear()
              await clearPersistedQueryCache()
            } else {
              await setQueryCacheOwner(cached.id)
              setUser(cached)
            }
          }
        }
      } finally {
        if (!cancelled) setLoading(false)
      }
    }
    void bootstrap()
    return () => {
      cancelled = true
    }
  }, [adoptUser, queryClient])

  // A failed token refresh clears the stored tokens (see api.ts). Without
  // this, React state would keep a stale user and the UI would look logged
  // in while every request 401s — surfacing as bogus "no data" states.
  useEffect(() => {
    const onExpired = () => {
      tokenStore.clear()
      queryClient.clear()
      wipeOfflineData()
      void clearPersistedQueryCache()
      setUser(null)
    }
    window.addEventListener('gso:auth-expired', onExpired)
    return () => window.removeEventListener('gso:auth-expired', onExpired)
  }, [queryClient])

  const login = useCallback(
    async (username: string, password: string) => {
      const next = await api.login(username, password)
      await adoptUser(next)
      setUser(next)
      return next
    },
    [adoptUser],
  )

  const logout = useCallback(() => {
    tokenStore.clear()
    // Security boundary: never leave one account's cached data on a shared
    // device after sign-out (covers account switching too). Pending offline
    // operations are included — the UI warns before this is called.
    queryClient.clear()
    wipeOfflineData()
    void clearPersistedQueryCache()
    setUser(null)
  }, [queryClient])

  const updateUser = useCallback((next: User) => setUser(next), [])

  const isStaff = Boolean(user?.role === 'ADMIN' || user?.role === 'STAFF')

  return (
    <AuthContext.Provider
      value={{
        user,
        loading,
        login,
        logout,
        updateUser,
        isStaff,
        isViewOnly: user?.is_view_only ?? false,
      }}
    >
      {children}
    </AuthContext.Provider>
  )
}

export function useAuth(): AuthContextValue {
  const context = useContext(AuthContext)
  if (!context) throw new Error('useAuth must be used within AuthProvider')
  return context
}
