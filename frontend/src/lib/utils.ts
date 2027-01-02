import { format, parseISO } from 'date-fns'
import type { Equipment, Facility, ReservationStatus, User } from './types'

export function cn(...classes: (string | false | null | undefined)[]): string {
  return classes.filter(Boolean).join(' ')
}

/**
 * Whether an authenticated account still needs to complete NORSU affiliation
 * onboarding.
 *
 * Administrator accounts are exempt: they administer the system rather than
 * reserve under a campus identity, so they must never be treated as an
 * unfinished regular user. The decision reuses the established role field
 * (never a display name, email, or hardcoded id) and is shared by every place
 * that decides whether to show the prompt or route to the affiliation step.
 *
 * `null` (no signed-in user yet) is never "needs onboarding", so nothing is
 * prompted while authentication or profile data is still loading.
 */
export function needsAffiliationOnboarding(
  user: Pick<User, 'role' | 'has_affiliation'> | null | undefined,
): boolean {
  if (!user) return false
  if (user.role === 'ADMIN') return false
  return !user.has_affiliation
}

/**
 * Convert a backend media/equipment image value into a URL the frontend can
 * render. This is the ONE centralized resolver for uploaded Django media —
 * do not construct media URLs in components.
 *
 * The Django API returns either:
 *   - a relative path like "/media/equipment/sound-system.jpg" or
 *   - an absolute URL in some deployment configurations.
 *
 * During development the Vite dev server proxies "/media" to Django, and in
 * production the frontend server exposes the shared media volume at "/media".
 * Therefore uploaded media paths are made same-origin even when Django
 * serializes them as absolute URLs (which may contain an internal API host or
 * an HTTP scheme behind an HTTPS proxy).
 *
 * Defensive normalization: a misconfigured MEDIA_URL (historically "media/"
 * without a leading slash) can make the API emit URLs like
 * "/api/equipment/media/...". The /media/ segment is salvaged from such
 * paths so images still render instead of showing a broken icon.
 *
 * Already-renderable browser URLs are returned untouched: a ``blob:`` URL is
 * the local preview of a newly picked File (it has no media path and the URL
 * parser reports its whole value as the pathname), and a ``data:`` URL is
 * inline bytes. Rewriting either one produces an unusable URL.
 */
export function getEquipmentImageUrl(image: string | null | undefined): string | null {
  if (!image) return null

  const value = image.trim()
  if (!value) return null

  if (/^(blob:|data:)/i.test(value)) return value

  try {
    const url = new URL(value, window.location.origin)

    // Resolve uploaded media through the frontend origin. This keeps URLs
    // accessible from other devices and avoids mixed-content or internal-host
    // failures when the API returns an absolute URL from behind a proxy.
    const mediaIndex = url.pathname.indexOf('/media/')
    if (mediaIndex !== -1) {
      return url.pathname.slice(mediaIndex) + url.search
    }

    // Some deployments may already return an absolute asset URL. Trust it.
    if (url.origin !== window.location.origin) {
      return url.toString()
    }

    // Fallback: relative path rendered from the current origin (Vite proxies
    // /media to Django in development).
    return url.origin + url.pathname
  } catch {
    return null
  }
}

/**
 * Every image for an equipment item, resolved to browser-usable URLs with the
 * primary image first — the single place that decides "which pictures does this
 * item have".
 *
 * The gallery is the source of truth; the legacy single `image` field is only
 * used when the gallery is empty (which the backend also guarantees, so old
 * records and old cached payloads both work). Filenames are never used here.
 */
export function equipmentImageUrls(
  equipment: Pick<Equipment, 'image' | 'images'> | null | undefined,
): string[] {
  if (!equipment) return []

  const gallery = [...(equipment.images ?? [])]
    .sort((a, b) => {
      if (a.is_primary !== b.is_primary) return a.is_primary ? -1 : 1
      if (a.display_order !== b.display_order) return a.display_order - b.display_order
      return 0
    })
    .map((image) => getEquipmentImageUrl(image.url))
    .filter((url): url is string => Boolean(url))

  if (gallery.length > 0) return gallery

  const legacy = getEquipmentImageUrl(equipment.image)
  return legacy ? [legacy] : []
}

/** The image an equipment item leads with, or null when it has none. */
export function equipmentPrimaryImageUrl(
  equipment: Pick<Equipment, 'image' | 'images'> | null | undefined,
): string | null {
  return equipmentImageUrls(equipment)[0] ?? null
}

/**
 * Every image for a facility, resolved to browser-usable URLs with the primary
 * image first — the single place that decides "which pictures does this
 * facility have".
 *
 * The gallery is the source of truth; the legacy single `image` field is only
 * used when the gallery is empty (which the backend also guarantees, so old
 * records and old cached payloads both work).
 */
export function facilityImageUrls(
  facility: Pick<Facility, 'image' | 'images'> | null | undefined,
): string[] {
  if (!facility) return []

  const gallery = [...(facility.images ?? [])]
    .sort((a, b) => {
      if (a.is_primary !== b.is_primary) return a.is_primary ? -1 : 1
      return (a.order ?? 0) - (b.order ?? 0)
    })
    .map((image) => getEquipmentImageUrl(image.url))
    .filter((url): url is string => Boolean(url))

  if (gallery.length > 0) return gallery

  const legacy = getEquipmentImageUrl(facility.image)
  return legacy ? [legacy] : []
}

/** The image a facility leads with, or null when it has none. */
export function facilityPrimaryImageUrl(
  facility: Pick<Facility, 'image' | 'images'> | null | undefined,
): string | null {
  return facilityImageUrls(facility)[0] ?? null
}

export function formatDate(date: string | Date): string {
  const parsed = typeof date === 'string' ? parseISO(date) : date
  return format(parsed, 'MMM d, yyyy')
}

export function formatTime(time: string): string {
  // "09:00" -> "9:00 AM"
  const [hours, minutes] = time.split(':').map(Number)
  const date = new Date()
  date.setHours(hours, minutes, 0, 0)
  return format(date, 'h:mm a')
}

export function formatDateTime(iso: string): string {
  if (!iso) return '—'
  return format(parseISO(iso), 'MMM d, yyyy · h:mm a')
}

/**
 * Format a money value from the pricing engine (fixed-point string or number)
 * as Philippine pesos, e.g. "5000.00" -> "₱5,000.00".
 *
 * Amounts come from the backend already rounded to 2 decimals; this only adds
 * grouping and the peso sign, so a rate is never recomputed in the browser.
 */
export function formatCurrency(value: string | number): string {
  const amount = typeof value === 'number' ? value : Number.parseFloat(value || '0')
  if (!Number.isFinite(amount)) return '₱0.00'
  return `₱${amount.toLocaleString('en-PH', {
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  })}`
}

/** Add thousand separators to the integer digits of a peso amount. */
function groupDigits(digits: string): string {
  const trimmed = digits.replace(/^0+(?=\d)/, '')
  return trimmed.replace(/\B(?=(\d{3})+(?!\d))/g, ',')
}

/**
 * Clean typed peso text into a raw input value: digits and at most one dot,
 * with no more than two decimal digits. Groups commas are removed.
 */
export function sanitizePesoInput(value: string): string {
  const cleaned = value.replace(/[^\d.]/g, '')
  const dot = cleaned.indexOf('.')
  if (dot === -1) return cleaned
  const intPart = cleaned.slice(0, dot)
  const decPart = cleaned.slice(dot + 1).replace(/\./g, '').slice(0, 2)
  return `${intPart}.${decPart}`
}

/**
 * Render a raw peso input value for display, e.g. "25450" -> "25,450.00".
 * A value without a typed decimal point always shows two decimals.
 */
export function formatPesoInput(raw: string): string {
  if (!raw) return ''
  const hasDot = raw.includes('.')
  const [intRaw, decRaw = ''] = raw.split('.')
  const grouped = groupDigits(intRaw.replace(/\D/g, '')) || (hasDot ? '0' : '')
  if (!hasDot) return `${grouped}.00`
  return `${grouped}.${decRaw}`
}

/** Turn a saved numeric amount into a raw peso input value. */
export function toPesoInputValue(value: string | number | null | undefined): string {
  const text = typeof value === 'number' ? value.toFixed(2) : String(value ?? '').trim()
  const raw = sanitizePesoInput(text)
  // A whole amount such as "5000.00" stays in integer mode so typing extends it.
  return /^\d+\.00$/.test(raw) ? raw.slice(0, -3) : raw
}

/** Complete a typed decimal part to two places, e.g. "25450.7" -> "25450.70". */
export function padPesoInput(raw: string): string {
  if (!raw || !raw.includes('.')) return raw
  const [intRaw, decRaw = ''] = raw.split('.')
  return `${intRaw || '0'}.${decRaw.padEnd(2, '0')}`
}

/** Map a count of meaningful characters (digits and dot) to a caret index. */
function caretFromMeaningful(display: string, meaningful: number): number {
  if (meaningful <= 0) return 0
  let seen = 0
  for (let index = 0; index < display.length; index += 1) {
    if (/[\d.]/.test(display[index])) {
      if (seen === meaningful) return index
      seen += 1
    }
  }
  return display.length
}

function countMeaningful(value: string): number {
  return value.replace(/[^\d.]/g, '').length
}

export interface PesoInputEdit {
  raw: string
  caret: number
}

/**
 * Apply one edit to the peso input and return the raw value plus the caret
 * position in the formatted display. Commas and the automatic ".00" suffix are
 * display-only, so editing stays natural and the caret never jumps to the end.
 */
export function applyPesoInputChange(
  nextValue: string,
  previousDisplay: string,
  previousRaw: string,
  caretPosition: number,
): PesoInputEdit {
  const caret = Math.max(0, Math.min(caretPosition, nextValue.length))
  const virtualDecimals = previousRaw !== '' && !previousRaw.includes('.')

  if (virtualDecimals && previousDisplay.endsWith('.00')) {
    const intDisplay = previousDisplay.slice(0, -3)
    const suffixStart = intDisplay.length

    if (nextValue.endsWith('.00')) {
      const editable = nextValue.slice(0, -3)
      const editableCaret = Math.min(caret, editable.length)
      const raw = sanitizePesoInput(editable)
      return {
        raw,
        caret: caretFromMeaningful(formatPesoInput(raw), countMeaningful(editable.slice(0, editableCaret))),
      }
    }

    // Typing inside the virtual ".00" suffix appends to the integer part.
    if (nextValue.startsWith(intDisplay) && caret > suffixStart) {
      const editable =
        nextValue.slice(0, suffixStart) + nextValue.slice(suffixStart + 3)
      const beforeCaret =
        caret <= suffixStart
          ? nextValue.slice(0, caret)
          : nextValue.slice(0, suffixStart) + nextValue.slice(suffixStart + 3, caret)
      const raw = sanitizePesoInput(editable)
      return {
        raw,
        caret: caretFromMeaningful(formatPesoInput(raw), countMeaningful(beforeCaret)),
      }
    }
  }

  const raw = sanitizePesoInput(nextValue)
  const beforeCaret = sanitizePesoInput(nextValue.slice(0, caret))
  return {
    raw,
    caret: caretFromMeaningful(formatPesoInput(raw), countMeaningful(beforeCaret)),
  }
}

export function weekdayLabel(dayOfWeek: number): string {
  return ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'][
    dayOfWeek
  ]
}

/**
 * Plural form of an equipment counting unit ("unit" | "piece" | "set" |
 * "pair" | "box" — all five follow the same +s/+es rule as "boxes").
 */
export function pluralizeUnit(unit: string): string {
  return unit === 'box' ? 'boxes' : `${unit}s`
}

export function initials(name: string): string {
  return name
    .split(' ')
    .map((part) => part[0])
    .filter(Boolean)
    .slice(0, 2)
    .join('')
    .toUpperCase()
}

export const STATUS_META: Record<
  ReservationStatus,
  { label: string; text: string; bg: string; dot: string }
> = {
  PENDING: {
    label: 'Pending',
    text: 'text-status-pending',
    bg: 'bg-status-pending-bg',
    dot: 'bg-status-pending',
  },
  APPROVED: {
    label: 'Approved',
    text: 'text-status-approved',
    bg: 'bg-status-approved-bg',
    dot: 'bg-status-approved',
  },
  ACTIVE: {
    label: 'Active',
    text: 'text-status-active',
    bg: 'bg-status-active-bg',
    dot: 'bg-status-active',
  },
  COMPLETED: {
    label: 'Completed',
    text: 'text-status-completed',
    bg: 'bg-status-completed-bg',
    dot: 'bg-status-completed',
  },
  REJECTED: {
    label: 'Rejected',
    text: 'text-status-rejected',
    bg: 'bg-status-rejected-bg',
    dot: 'bg-status-rejected',
  },
  CANCELLED: {
    label: 'Cancelled',
    text: 'text-status-cancelled',
    bg: 'bg-status-cancelled-bg',
    dot: 'bg-status-cancelled',
  },
  EXPIRED: {
    label: 'Expired',
    text: 'text-status-expired',
    bg: 'bg-status-expired-bg',
    dot: 'bg-status-expired',
  },
}

export function downloadFile(url: string) {
  // Exports carry Content-Disposition, so a plain anchor works with the
  // Authorization header added by the service layer only if we fetch first.
  fetch(url)
    .then((response) => {
      if (!response.ok) throw new Error('Export failed')
      const disposition = response.headers.get('Content-Disposition') || ''
      const match = disposition.match(/filename="?([^";]+)"?/)
      const filename = match?.[1] ?? 'report'
      return response.blob().then((blob) => ({ blob, filename }))
    })
    .then(({ blob, filename }) => {
      const objectUrl = URL.createObjectURL(blob)
      const anchor = document.createElement('a')
      anchor.href = objectUrl
      anchor.download = filename
      document.body.appendChild(anchor)
      anchor.click()
      anchor.remove()
      URL.revokeObjectURL(objectUrl)
    })
    .catch((error) => console.error(error))
}
