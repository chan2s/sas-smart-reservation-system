import { Download, Smartphone, X } from 'lucide-react'
import { Card } from '@/components/ui/Card'
import { cn } from '@/lib/utils'

export const ANDROID_APP_DOWNLOAD_URL =
  'https://sasreserve.pgsytems.asia/downloads/gso-reserve.apk'

type AppPlatform = 'android' | 'ios' | 'desktop' | 'unsupported'

function getPlatform(): AppPlatform {
  if (typeof navigator === 'undefined') return 'desktop'
  const userAgent = navigator.userAgent
  if (/Android/i.test(userAgent)) return 'android'
  if (/iPhone|iPad|iPod/i.test(userAgent) ||
    (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1)) return 'ios'
  if (/Windows|Macintosh|Linux|X11/i.test(userAgent)) return 'desktop'
  return 'unsupported'
}

function DownloadAction() {
  return (
    <a
      href={ANDROID_APP_DOWNLOAD_URL}
      download="gso-reserve.apk"
      className="inline-flex min-h-11 items-center justify-center gap-2 rounded-lg bg-brand px-5 text-sm font-medium text-white shadow-sm transition-colors hover:bg-brand-dark focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-brand"
    >
      <Download className="size-4" aria-hidden="true" />
      Download APK
    </a>
  )
}

function PlatformDetails({ variant }: { variant: 'notice' | 'card' }) {
  const platform = getPlatform()

  return (
    <div className="mt-4">
      {variant === 'card' && (
        <p className="text-sm font-medium text-ink">Supported platform: Android</p>
      )}
      {platform === 'android' || platform === 'desktop' ? (
        <>
          <DownloadAction />
          <p className="mt-2 text-xs text-muted">
            If the download does not start, check your connection and try again.
          </p>
        </>
      ) : null}
      {platform === 'ios' ? (
        <p className={cn('text-sm text-body', variant === 'card' ? 'mt-2' : '')}>
          The Android APK can be installed on Android devices. iPhone and iPad users can continue using the website.
        </p>
      ) : platform === 'desktop' || platform === 'android' ? (
        <p className="mt-2 text-sm text-body">
          Android users can install the APK. iPhone and iPad users can continue using the website.
        </p>
      ) : (
        <p className="mt-2 text-sm text-body">
          The APK is for Android devices. iPhone and iPad users can continue using the website.
        </p>
      )}
    </div>
  )
}

export function AndroidAppPromotion({
  variant = 'card',
  className,
  onDismiss,
}: {
  variant?: 'card' | 'notice'
  className?: string
  onDismiss?: () => void
}) {
  const content = (
    <div className="flex items-start gap-3">
      <span
        className="flex size-11 shrink-0 items-center justify-center rounded-xl bg-brand/10 text-brand"
        aria-hidden="true"
      >
        <Smartphone className="size-5" />
      </span>
      <div className="min-w-0 flex-1">
        <p className="text-xs font-semibold uppercase tracking-wide text-brand">
          GSO RESERVE ANDROID APP
        </p>
        <h2 className="mt-0.5 text-[17px] font-semibold text-ink">
          {variant === 'notice'
            ? 'Install GSO Reserve Mobile App'
            : 'Install GSO Reserve Android App'}
        </h2>
        <p className="mt-1 text-sm text-body">
          {variant === 'notice'
            ? 'Get convenient access to facility reservations, reservation tracking, and other supported mobile features.'
            : 'Download the official Android application for convenient access to GSO Reserve.'}
        </p>
        <PlatformDetails variant={variant} />
      </div>
      {onDismiss && (
        <button
          type="button"
          onClick={onDismiss}
          aria-label="Dismiss Android app download notice"
          className="flex size-9 shrink-0 items-center justify-center rounded-lg text-muted hover:bg-soft hover:text-ink focus-ring"
        >
          <X className="size-4" aria-hidden="true" />
        </button>
      )}
    </div>
  )

  if (variant === 'notice') {
    return (
      <section
        aria-label="GSO Reserve Android app"
        className={cn(
          'pointer-events-auto w-full rounded-xl border border-line bg-surface p-3.5 shadow-pop animate-fade-up',
          className,
        )}
      >
        {content}
      </section>
    )
  }

  return <Card className={cn('mt-6', className)}>{content}</Card>
}
