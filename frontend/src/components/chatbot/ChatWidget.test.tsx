import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { MemoryRouter } from 'react-router-dom'

const mutate = vi.hoisted(() => vi.fn())

vi.mock('@/hooks/queries', () => ({
  useChatbot: () => ({ mutate, isPending: false }),
}))

vi.mock('@/hooks/useAuth', () => ({
  useAuth: () => ({ user: null }),
}))

import { ChatWidget } from './ChatWidget'

beforeEach(() => {
  mutate.mockImplementation((message: string, options: { onSuccess?: (response: unknown) => void }) => {
    options.onSuccess?.({
      message: `Reply to ${message}`,
      intent: 'test',
      source: 'database',
      suggestions: [],
    })
  })
})

afterEach(() => {
  cleanup()
  vi.clearAllMocks()
})

function renderWidget() {
  return render(
    <MemoryRouter>
      <ChatWidget />
    </MemoryRouter>,
  )
}

function openAndSend(message = 'Hello assistant') {
  renderWidget()
  fireEvent.click(screen.getByRole('button', { name: 'Open assistant' }))
  const input = screen.getByRole('textbox', { name: 'Message' })
  fireEvent.change(input, { target: { value: message } })
  fireEvent.click(screen.getByRole('button', { name: 'Send message' }))
  expect(screen.getByText(message)).toBeTruthy()
  expect(screen.getByText(`Reply to ${message}`)).toBeTruthy()
}

describe('ChatWidget clear conversation confirmation', () => {
  it('opens a centered modal outside the chat panel and Cancel keeps messages', () => {
    openAndSend()
    const trigger = screen.getByRole('button', { name: 'Clear conversation' })
    trigger.focus()
    fireEvent.click(trigger)

    const dialog = screen.getByRole('dialog', { name: 'Clear conversation?' })
    expect(dialog.getAttribute('aria-modal')).toBe('true')
    expect(
      within(dialog).getByText(
        'Are you sure you want to clear this conversation? This action will remove all messages from your current chatbot conversation.',
      ),
    ).toBeTruthy()
    // The dialog is portaled to body, not nested in the chat panel (whose
    // overflow-hidden header caused the old clipped popover).
    expect(dialog.closest('[aria-label="GSU Reserve assistant"]')).toBeNull()
    expect(dialog.parentElement?.parentElement).toBe(document.body)

    fireEvent.click(within(dialog).getByRole('button', { name: 'Cancel' }))
    expect(screen.queryByRole('dialog', { name: 'Clear conversation?' })).toBeNull()
    expect(screen.getByText('Hello assistant')).toBeTruthy()
    expect(screen.getByText('Reply to Hello assistant')).toBeTruthy()
    expect(trigger).toHaveFocus()
  })

  it('Escape and backdrop clicks close the modal without clearing', () => {
    openAndSend()
    const trigger = screen.getByRole('button', { name: 'Clear conversation' })

    fireEvent.click(trigger)
    fireEvent.keyDown(document, { key: 'Escape' })
    expect(screen.queryByRole('dialog', { name: 'Clear conversation?' })).toBeNull()
    expect(screen.getByText('Hello assistant')).toBeTruthy()

    fireEvent.click(trigger)
    const dialog = screen.getByRole('dialog', { name: 'Clear conversation?' })
    const backdrop = dialog.previousElementSibling as HTMLElement
    fireEvent.click(backdrop)
    expect(screen.queryByRole('dialog', { name: 'Clear conversation?' })).toBeNull()
    expect(screen.getByText('Hello assistant')).toBeTruthy()
  })

  it('Clear conversation removes messages and resets the initial state', () => {
    openAndSend()
    fireEvent.click(screen.getByRole('button', { name: 'Clear conversation' }))

    const dialog = screen.getByRole('dialog', { name: 'Clear conversation?' })
    fireEvent.click(within(dialog).getByRole('button', { name: 'Clear conversation' }))

    expect(screen.queryByRole('dialog', { name: 'Clear conversation?' })).toBeNull()
    expect(screen.queryByText('Hello assistant')).toBeNull()
    expect(screen.queryByText('Reply to Hello assistant')).toBeNull()
    expect(screen.getByText('What is GSU Reserve?')).toBeTruthy()
    // The trash icon unmounts with the messages, so focus returns to the input.
    expect(screen.getByRole('textbox', { name: 'Message' })).toHaveFocus()
  })
})
