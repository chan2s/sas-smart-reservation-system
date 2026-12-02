import { AndroidAppPromotion } from '@/components/apps/AndroidAppPromotion'

/** Settings entry point for the official native Android application. */
export function InstallAppSection({ className }: { className?: string }) {
  return <AndroidAppPromotion className={className} />
}
