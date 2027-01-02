import { useEffect, useRef, useState, type ReactNode } from 'react'
import { cn } from '@/lib/utils'

export function Dropdown({
  trigger,
  children,
  align = 'right',
  className,
  panelClassName,
}: {
  trigger: ReactNode
  children: ReactNode | ((close: () => void) => ReactNode)
  align?: 'left' | 'right'
  className?: string
  /**
   * Replaces the default panel sizing/positioning classes (width, max-height,
   * scroll and anchor). `cn` is a plain join, not tailwind-merge, so passing a
   * value here must supply the complete positioning model — used by the
   * notification panel to switch to a viewport-anchored layout on mobile.
   */
  panelClassName?: string
}) {
  const [open, setOpen] = useState(false)
  const ref = useRef<HTMLDivElement>(null)

  useEffect(() => {
    if (!open) return
    const onPointerDown = (event: MouseEvent) => {
      if (ref.current && !ref.current.contains(event.target as Node)) setOpen(false)
    }
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape') setOpen(false)
    }
    document.addEventListener('mousedown', onPointerDown)
    document.addEventListener('keydown', onKeyDown)
    return () => {
      document.removeEventListener('mousedown', onPointerDown)
      document.removeEventListener('keydown', onKeyDown)
    }
  }, [open])

  return (
    <div ref={ref} className={cn('relative', className)}>
      <button
        type="button"
        onClick={() => setOpen((value) => !value)}
        aria-haspopup="menu"
        aria-expanded={open}
        className="focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-brand"
      >
        {trigger}
      </button>
      {open && (
        <div
          role="menu"
          className={cn(
            'z-30 rounded-xl border border-line bg-surface shadow-pop animate-fade-up',
            panelClassName ??
              cn(
                'absolute mt-2 max-h-[70vh] min-w-[180px] max-w-[calc(100vw-1rem)] overflow-y-auto p-1.5',
                align === 'right' ? 'right-0' : 'left-0',
              ),
          )}
        >
          {typeof children === 'function' ? children(() => setOpen(false)) : children}
        </div>
      )}
    </div>
  )
}

export function MenuItem({
  onClick,
  children,
  danger,
  disabled,
  title,
}: {
  onClick?: () => void
  children: ReactNode
  danger?: boolean
  disabled?: boolean
  title?: string
}) {
  return (
    <button
      type="button"
      role="menuitem"
      onClick={onClick}
      disabled={disabled}
      title={title}
      className={cn(
        'flex w-full items-center gap-2.5 rounded-lg px-3 py-2 text-left text-sm transition-colors',
        'focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-brand',
        disabled && 'cursor-not-allowed opacity-50',
        danger
          ? 'text-status-rejected hover:bg-status-rejected-bg'
          : 'text-ink hover:bg-soft',
      )}
    >
      {children}
    </button>
  )
}