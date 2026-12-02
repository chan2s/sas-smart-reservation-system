import { useEffect, useState, type ReactNode } from 'react'
import { RefreshCw, Sparkles } from 'lucide-react'
import { AndroidAppPromotion } from '@/components/apps/AndroidAppPromotion'
import { usePwa } from '@/hooks/usePwa'

const NOTICE_DELAY_MS = 1500
const INSTALL_DISMISSED_AT_KEY = 'sas_pwa_install_dismissed_at'
const LEGACY_INSTALL_DISMISSED_KEY = 'sas_pwa_install_dismissed'
const INSTALL_REPROMPT_AFTER_MS = 7 * 24 * 60 * 60 * 1000

function wasPromotionDismissedRecently(): boolean {
  if (typeof window === 'undefined') return false
  try {
    const dismissedAt = Number(window.localStorage.getItem(INSTALL_DISMISSED_AT_KEY))
    if (Number.isFinite(dismissedAt) && dismissedAt > 0) {
      return Date.now() - dismissedAt < INSTALL_REPROMPT_AFTER_MS
    }
    if (window.localStorage.getItem(LEGACY_INSTALL_DISMISSED_KEY) === '1') {
      window.localStorage.setItem(INSTALL_DISMISSED_AT_KEY, String(Date.now()))
      window.localStorage.removeItem(LEGACY_INSTALL_DISMISSED_KEY)
      return true
    }
    return false
  } catch {
    return false
  }
}

function rememberPromotionDismissal(): void {
  try {
    window.localStorage.setItem(INSTALL_DISMISSED_AT_KEY, String(Date.now()))
    window.localStorage.removeItem(LEGACY_INSTALL_DISMISSED_KEY)
  } catch {
    // Keep the in-memory dismissal even when browser storage is unavailable.
  }
}

/** Android app promotion plus the independent service-worker update notice. */
export function PwaNotices() {
  const [dismissed, setDismissed] = useState(wasPromotionDismissedRecently)

  function dismissPromotion() {
    rememberPromotionDismissal()
    setDismissed(true)
  }

  return (
    <div className="pointer-events-none fixed inset-x-4 bottom-4 z-[55] flex flex-col items-start gap-2 sm:inset-x-auto sm:left-4 sm:max-w-sm">
      <UpdateNotice />
      {!dismissed && (
        <DelayedAppearance delay={NOTICE_DELAY_MS}>
          <AndroidAppPromotion variant="notice" onDismiss={dismissPromotion} />
        </DelayedAppearance>
      )}
    </div>
  )
}

function DelayedAppearance({ delay, children }: { delay: number; children: ReactNode }) {
  const [ready, setReady] = useState(false)

  useEffect(() => {
    const timer = window.setTimeout(() => setReady(true), delay)
    return () => window.clearTimeout(timer)
  }, [delay])

  if (!ready) return null
  return <>{children}</>
}

function UpdateNotice() {
  const { updateAvailable, acceptUpdate, dismissUpdate } = usePwa()
  if (!updateAvailable) return null
  return (
    <div
      role="status"
      aria-live="polite"
      className="pointer-events-auto w-full rounded-xl border border-brand/20 bg-surface p-3.5 shadow-pop animate-fade-up"
    >
      <div className="flex items-start gap-3">
        <Sparkles className="mt-0.5 size-4.5 shrink-0 text-brand" aria-hidden="true" />
        <div className="flex-1">
          <p className="text-sm font-semibold text-ink">A new version is available.</p>
          <p className="mt-0.5 text-xs text-body">
            Reload to update. Your unsaved work stays until you choose to reload.
          </p>
          <div className="mt-2.5 flex items-center gap-2">
            <button
              type="button"
              onClick={acceptUpdate}
              className="inline-flex h-8 items-center gap-1.5 rounded-lg bg-brand px-3 text-[13px] font-medium text-white transition-opacity hover:opacity-90 focus-ring"
            >
              <RefreshCw className="size-3.5" aria-hidden="true" />
              Reload
            </button>
            <button
              type="button"
              onClick={dismissUpdate}
              className="inline-flex h-8 items-center rounded-lg px-3 text-[13px] font-medium text-body transition-colors hover:bg-soft hover:text-ink focus-ring"
            >
              Later
            </button>
          </div>
        </div>
      </div>
    </div>
  )
}
