import { useEffect, useId, useRef, type RefObject } from 'react'
import { createPortal } from 'react-dom'
import { Trash2 } from 'lucide-react'
import { Button } from '@/components/ui/Button'

const TITLE = 'Clear conversation?'
const DESCRIPTION =
  'Are you sure you want to clear this conversation? This action will remove all messages from your current chatbot conversation.'

/**
 * Confirmation dialog for clearing the chatbot conversation.
 *
 * Rendered through a portal on document.body so it is never clipped by the
 * chat panel's overflow, transforms, or stacking context. It is centered on
 * every viewport size and follows the shared Modal focus/inert contract:
 * focus starts on Cancel, Tab stays inside the dialog, Escape or a backdrop
 * click cancels, and focus returns to the trigger (the trash icon) on close.
 */
export function ClearConversationDialog({
  open,
  onClose,
  onConfirm,
  fallbackFocusRef,
}: {
  open: boolean
  onClose: () => void
  onConfirm: () => void
  /** Used when the trigger disappeared, e.g. after the conversation cleared. */
  fallbackFocusRef?: RefObject<HTMLElement | null>
}) {
  const titleId = useId()
  const descriptionId = useId()
  const panelRef = useRef<HTMLDivElement>(null)
  const cancelRef = useRef<HTMLButtonElement>(null)
  const onCloseRef = useRef(onClose)
  const onConfirmRef = useRef(onConfirm)

  useEffect(() => {
    onCloseRef.current = onClose
    onConfirmRef.current = onConfirm
  })

  useEffect(() => {
    if (!open) return
    const panel = panelRef.current
    const appRoot = document.getElementById('root')
    const previousInert = appRoot?.inert ?? false
    const previousAriaHidden = appRoot?.getAttribute('aria-hidden') ?? null
    const previousOverflow = document.body.style.overflow
    const previouslyFocused =
      document.activeElement instanceof HTMLElement ? document.activeElement : null

    // Make the rest of the app inert while the dialog is open, so pointer and
    // keyboard users cannot interact with the chat or page behind it.
    if (appRoot) {
      appRoot.inert = true
      appRoot.setAttribute('aria-hidden', 'true')
    }
    document.body.style.overflow = 'hidden'

    const getFocusables = () =>
      panel
        ? Array.from(
            panel.querySelectorAll<HTMLElement>(
              'button:not([disabled]), [href], input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])',
            ),
          )
        : []

    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape') {
        event.preventDefault()
        onCloseRef.current()
        return
      }
      if (event.key !== 'Tab') return
      const focusables = getFocusables()
      if (focusables.length === 0) {
        event.preventDefault()
        panel?.focus()
        return
      }
      const first = focusables[0]
      const last = focusables[focusables.length - 1]
      if (event.shiftKey && (document.activeElement === first || document.activeElement === panel)) {
        event.preventDefault()
        last.focus()
      } else if (!event.shiftKey && document.activeElement === last) {
        event.preventDefault()
        first.focus()
      }
    }

    document.addEventListener('keydown', onKeyDown)
    // Safe default: Enter cannot immediately destroy the conversation.
    cancelRef.current?.focus()

    return () => {
      document.removeEventListener('keydown', onKeyDown)
      document.body.style.overflow = previousOverflow
      if (appRoot) {
        appRoot.inert = previousInert
        if (previousAriaHidden === null) appRoot.removeAttribute('aria-hidden')
        else appRoot.setAttribute('aria-hidden', previousAriaHidden)
      }
      if (previouslyFocused?.isConnected) previouslyFocused.focus()
      else fallbackFocusRef?.current?.focus()
    }
  }, [open, fallbackFocusRef])

  if (!open) return null

  return createPortal(
    <div className="fixed inset-0 z-[100] flex items-center justify-center p-4 sm:p-6">
      <div
        className="absolute inset-0 bg-ink/40"
        aria-hidden="true"
        onClick={onClose}
      />
      <div
        ref={panelRef}
        tabIndex={-1}
        role="dialog"
        aria-modal="true"
        aria-labelledby={titleId}
        aria-describedby={descriptionId}
        className="relative w-full max-w-md rounded-2xl border border-line bg-surface p-5 shadow-float focus:outline-none sm:p-6"
      >
        <div className="flex items-start gap-3.5">
          <span
            className="flex size-10 shrink-0 items-center justify-center rounded-full bg-status-rejected-bg text-status-rejected"
            aria-hidden="true"
          >
            <Trash2 className="size-5" />
          </span>
          <div className="min-w-0">
            <h2 id={titleId} className="text-lg font-semibold text-ink">
              {TITLE}
            </h2>
            <p id={descriptionId} className="mt-1.5 text-sm leading-relaxed text-body">
              {DESCRIPTION}
            </p>
          </div>
        </div>
        <div className="mt-5 flex flex-col gap-2 sm:flex-row sm:justify-end sm:gap-3">
          <Button
            ref={cancelRef}
            type="button"
            variant="outline"
            onClick={onClose}
            className="w-full sm:w-auto"
          >
            Cancel
          </Button>
          <Button
            type="button"
            variant="danger"
            onClick={() => onConfirmRef.current()}
            className="w-full sm:w-auto"
          >
            Clear conversation
          </Button>
        </div>
      </div>
    </div>,
    document.body,
  )
}
