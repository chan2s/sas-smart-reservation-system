import { useCallback, useEffect, useRef, useState } from 'react'
import { ImageOff, ChevronLeft, ChevronRight } from 'lucide-react'
import './DepthCarousel.css'

export interface DepthCarouselItem {
  id?: number | string
  image?: string | null
  alt: string
  label?: string
}

interface DepthCarouselProps {
  items: DepthCarouselItem[]
  depth?: number
  spread?: number
  tilt?: number
  tiltDirection?: 'left' | 'right'
  perspective?: number
  /** Number of cards shown on either side of the active card on wide screens. */
  visibleCards?: number
  falloff?: number
  blur?: number
  autoplay?: boolean
  loop?: boolean
  ariaLabel?: string
  itemLabel?: string
  fallbackLabel?: string
  cardShape?: 'portrait' | 'landscape'
  imageFit?: 'cover' | 'contain'
  onActiveChange?: (index: number, item: DepthCarouselItem) => void
}

function shortestOffset(index: number, activeIndex: number, count: number, loop: boolean) {
  const offset = index - activeIndex
  if (!loop || count < 2) return offset

  const wrappedForward = (offset + count) % count
  return wrappedForward > count / 2 ? wrappedForward - count : wrappedForward
}

export default function DepthCarousel({
  items,
  depth = 220,
  spread = 90,
  tilt = 22,
  tiltDirection = 'right',
  perspective = 1400,
  visibleCards = 4,
  falloff = 0.2,
  blur = 6,
  autoplay = false,
  loop = false,
  ariaLabel = 'Items',
  itemLabel = 'item',
  fallbackLabel = 'Image unavailable',
  cardShape = 'portrait',
  imageFit = 'cover',
  onActiveChange,
}: DepthCarouselProps) {
  const [activeIndex, setActiveIndex] = useState(0)
  const [viewportWidth, setViewportWidth] = useState(
    () => (typeof window === 'undefined' ? 1280 : window.innerWidth),
  )
  const [reducedMotion, setReducedMotion] = useState(false)
  const [paused, setPaused] = useState(false)
  const [failedImages, setFailedImages] = useState<Set<string>>(() => new Set())
  const onActiveChangeRef = useRef(onActiveChange)
  onActiveChangeRef.current = onActiveChange

  useEffect(() => {
    const updateWidth = () => setViewportWidth(window.innerWidth)
    window.addEventListener('resize', updateWidth, { passive: true })
    return () => window.removeEventListener('resize', updateWidth)
  }, [])

  useEffect(() => {
    const media = window.matchMedia('(prefers-reduced-motion: reduce)')
    const updatePreference = () => setReducedMotion(media.matches)
    updatePreference()
    media.addEventListener('change', updatePreference)
    return () => media.removeEventListener('change', updatePreference)
  }, [])

  useEffect(() => {
    setActiveIndex((current) => Math.min(current, Math.max(0, items.length - 1)))
  }, [items.length])

  const currentIndex = Math.min(activeIndex, Math.max(0, items.length - 1))
  const currentItem = items[currentIndex]

  useEffect(() => {
    if (currentItem) onActiveChangeRef.current?.(currentIndex, currentItem)
  }, [currentIndex, currentItem])

  const goTo = useCallback(
    (index: number) => {
      if (items.length < 1) return
      const nextIndex = loop
        ? (index + items.length) % items.length
        : Math.max(0, Math.min(items.length - 1, index))
      setActiveIndex(nextIndex)
    },
    [items.length, loop],
  )

  useEffect(() => {
    if (!autoplay || reducedMotion || paused || items.length < 2) return
    const timer = window.setInterval(() => {
      setActiveIndex((current) => {
        if (loop) return (current + 1) % items.length
        return current === items.length - 1 ? 0 : current + 1
      })
    }, 5200)
    return () => window.clearInterval(timer)
  }, [autoplay, items.length, loop, paused, reducedMotion])

  const compact = viewportWidth < 640
  const tablet = viewportWidth >= 640 && viewportWidth < 1024
  const responsiveSpread = compact ? 48 : tablet ? Math.min(spread, 68) : spread
  const responsiveDepth = compact ? 125 : tablet ? Math.min(depth, 175) : depth
  const responsiveTilt = compact ? Math.min(tilt, 13) : tablet ? Math.min(tilt, 17) : tilt
  const responsiveVisibleCards = compact ? 1 : tablet ? Math.min(2, visibleCards) : visibleCards
  const rotationSign = tiltDirection === 'right' ? -1 : 1

  return (
    <div
      className="depth-carousel"
      role="region"
      aria-roledescription="carousel"
      aria-label={ariaLabel}
      style={{ perspective: `${perspective}px` }}
      onMouseEnter={() => setPaused(true)}
      onMouseLeave={() => setPaused(false)}
      onFocus={() => setPaused(true)}
      onBlur={(event) => {
        if (!event.currentTarget.contains(event.relatedTarget as Node | null)) setPaused(false)
      }}
    >
      <div className="depth-carousel__stage">
        {items.map((item, index) => {
          const offset = shortestOffset(index, currentIndex, items.length, loop)
          const distance = Math.abs(offset)
          const isVisible = distance <= responsiveVisibleCards
          const scale = Math.max(0.46, 1 - distance * falloff)
          const rotation = offset * responsiveTilt * rotationSign
          const cardBlur = reducedMotion ? 0 : Math.min(blur * distance, blur * 1.5)
          const failed = item.image ? failedImages.has(item.image) : false

          return (
            <button
              key={item.id ?? `${item.alt}-${index}`}
              type="button"
              className={`depth-carousel__card${index === currentIndex ? ' is-active' : ''}${cardShape === 'landscape' ? ' is-landscape' : ''}${imageFit === 'contain' ? ' has-contained-image' : ''}`}
              aria-label={`Show ${item.label ?? item.alt}`}
              aria-pressed={index === currentIndex}
              aria-hidden={!isVisible}
              tabIndex={isVisible ? 0 : -1}
              onClick={() => goTo(index)}
              style={{
                zIndex: 30 - distance,
                opacity: isVisible ? Math.max(0.3, 1 - distance * 0.16) : 0,
                filter: `blur(${cardBlur}px)`,
                pointerEvents: isVisible ? 'auto' : 'none',
                transform: `translate(-50%, -50%) translateX(${offset * responsiveSpread}px) translateZ(${-distance * responsiveDepth}px) rotateY(${rotation}deg) scale(${scale})`,
                visibility: isVisible ? 'visible' : 'hidden',
              }}
            >
              {item.image && !failed ? (
                <img
                  className="depth-carousel__image"
                  src={item.image}
                  alt=""
                  draggable={false}
                  loading={distance > 1 ? 'lazy' : 'eager'}
                  onError={() =>
                    setFailedImages((current) => new Set(current).add(item.image as string))
                  }
                />
              ) : (
                <span className="depth-carousel__fallback" aria-hidden>
                  <ImageOff className="size-8" aria-hidden />
                  <span>{fallbackLabel}</span>
                </span>
              )}
              <span className="depth-carousel__caption">{item.label ?? item.alt}</span>
            </button>
          )
        })}
      </div>

      {items.length > 1 && (
        <div className="depth-carousel__controls">
          <button
            type="button"
            className="depth-carousel__arrow"
            aria-label={`Previous ${itemLabel}`}
            onClick={() => goTo(currentIndex - 1)}
          >
            <ChevronLeft aria-hidden />
          </button>
          <div className="depth-carousel__indicators" aria-label={`Choose ${ariaLabel.toLowerCase()}`}>
            {items.map((item, index) => (
              <button
                key={item.id ?? `${item.alt}-indicator-${index}`}
                type="button"
                className={`depth-carousel__indicator${index === currentIndex ? ' is-active' : ''}`}
                aria-label={`Show ${item.label ?? item.alt}`}
                aria-current={index === currentIndex ? 'true' : undefined}
                onClick={() => goTo(index)}
              />
            ))}
          </div>
          <button
            type="button"
            className="depth-carousel__arrow"
            aria-label={`Next ${itemLabel}`}
            onClick={() => goTo(currentIndex + 1)}
          >
            <ChevronRight aria-hidden />
          </button>
        </div>
      )}
    </div>
  )
}
