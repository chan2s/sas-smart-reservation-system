import { useEffect, useState } from 'react'
import { Building2 } from 'lucide-react'
import { cn } from '@/lib/utils'
import type { FacilityType } from '@/lib/types'

// Solid, type-based neutral backgrounds used until real facility photos exist.
const backgrounds: Record<FacilityType, string> = {
  GYMNASIUM: 'bg-slate-800',
  CAFETERIA: 'bg-stone-700',
  AVR: 'bg-indigo-950',
  MULTI_PURPOSE: 'bg-blue-950',
  OUTDOOR: 'bg-emerald-950',
  OTHER: 'bg-slate-700',
}

export function FacilityImage({
  name,
  facilityType,
  src,
  className,
  rounded = 'rounded-xl',
  fit = 'cover',
  alt,
}: {
  name: string
  facilityType: FacilityType
  src?: string | null
  className?: string
  rounded?: string
  /** 'contain' shows the whole picture without cropping (used in the viewer). */
  fit?: 'cover' | 'contain'
  /** Overrides the default `<name> facility` alt text. */
  alt?: string
}) {
  // A URL that fails to load (moved/deleted file, bad media path) must never
  // show the browser's broken-image icon — fall back to the same placeholder
  // used when there is no image at all.
  const [failed, setFailed] = useState(false)

  useEffect(() => {
    setFailed(false)
  }, [src])

  if (src && !failed) {
    return (
      <img
        src={src}
        alt={alt ?? `${name} facility`}
        loading="lazy"
        onError={() => setFailed(true)}
        className={cn(
          fit === 'contain' ? 'object-contain' : 'h-full w-full object-cover',
          rounded,
          className,
        )}
      />
    )
  }
  return (
    <div
      role="img"
      aria-label={alt ?? `${name} facility`}
      className={cn(
        'relative flex h-full w-full items-center justify-center overflow-hidden',
        backgrounds[facilityType] ?? backgrounds.OTHER,
        rounded,
        className,
      )}
    >
      {/* Subtle geometric decoration */}
      <div
        className="absolute -right-8 -top-10 size-36 rounded-full border-[14px] border-white/25"
        aria-hidden
      />
      <div
        className="absolute -bottom-12 -left-6 size-32 rounded-full border-[10px] border-white/20"
        aria-hidden
      />
      <Building2 className="relative size-10 text-ink/30" aria-hidden />
    </div>
  )
}
