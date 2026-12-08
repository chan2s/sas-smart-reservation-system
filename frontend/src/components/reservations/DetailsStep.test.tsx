import { afterEach, describe, expect, it, vi } from 'vitest'
import { useState } from 'react'
import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { DetailsStep } from './DetailsStep'
import type { EventDetailsDraft } from '@/lib/reservationDraft'
import type { SuggestedResource } from '@/hooks/useSuggestedResources'
import type { ReservableResource } from '@/lib/types'

const details: EventDetailsDraft = {
  eventName: '',
  eventType: '',
  expectedParticipants: '',
  purpose: '',
  staffNotes: '',
}

const suggestion: SuggestedResource = {
  equipmentId: 21,
  name: 'Presentation Projector',
  category: 'Projectors',
  unit: 'unit',
  quantity: 1,
  recommended: 1,
  available: 2,
  status: 'AVAILABLE',
  warning: null,
  reason: 'Recommended for a presentation.',
  calculation: '1 × 1',
  unitPrice: null,
  estimatedCost: null,
  feeApplies: false,
}

function resource(id: number, name: string): ReservableResource {
  return {
    id,
    name,
    category: { id: 1, name: 'Projectors', icon: '', description: '' },
    description: '',
    total_quantity: 4,
    unit: 'unit',
    status: 'AVAILABLE',
    status_label: 'Available',
    image: null,
    availability: { total: 4, available: 4, reserved: 0, under_maintenance: 0, status: 'AVAILABLE' },
  }
}

function detailsStepProps(
  overrides: Partial<React.ComponentProps<typeof DetailsStep>> = {},
): React.ComponentProps<typeof DetailsStep> {
  return {
    details,
    onDetailsChange: vi.fn(),
    contact: { name: 'Juan Dela Cruz', phone: '09171234567' },
    onContactChange: vi.fn(),
    reservingAs: 'General Services Office',
    capacity: 100,
    facilityName: 'Audio-Visual Room',
    suggestions: [suggestion],
    suggestionsLoading: false,
    suggestionsError: false,
    items: {},
    onQuantity: vi.fn(),
    onToggleSuggestion: vi.fn(),
    onIgnoreSuggestion: vi.fn(),
    equipment: [],
    resourcesLoading: false,
    focusAttempt: 0,
    showAllErrors: false,
    approvalLetterFile: null,
    onApprovalLetterFile: vi.fn(),
    showApprovalLetter: true,
    ...overrides,
  }
}

function renderDetailsStep(overrides: Partial<React.ComponentProps<typeof DetailsStep>> = {}) {
  const props = detailsStepProps(overrides)
  return { ...render(<DetailsStep {...props} />), props }
}

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

describe('DetailsStep reservation form presentation', () => {
  it('shows required-field validation and keeps event and contact sections aligned', () => {
    renderDetailsStep({ showAllErrors: true })

    expect(screen.getByRole('heading', { name: 'Event information' })).toBeInTheDocument()
    expect(screen.getByRole('heading', { name: 'Contact information' })).toBeInTheDocument()
    expect(screen.getByLabelText('Event name')).toHaveAttribute('aria-invalid', 'true')
    expect(screen.getByLabelText('Event type')).toHaveAttribute('aria-invalid', 'true')
    expect(screen.getByLabelText('Expected participants')).toHaveAttribute('aria-invalid', 'true')
    expect(screen.getByLabelText('Purpose')).toHaveAttribute('aria-invalid', 'true')
    fireEvent.click(screen.getByRole('button', { name: 'Edit' }))
    expect(screen.getByLabelText('Contact phone')).toHaveAttribute('aria-invalid', 'false')
  })

  it('gives public bookers organization guidance without referring to a profile', () => {
    renderDetailsStep({ reservingAs: '', publicReservation: true })

    expect(screen.getByText('No organization selected')).toBeInTheDocument()
    expect(screen.getByText(/Select or enter an organization in the Organization step\./)).toBeInTheDocument()
    expect(screen.queryByText(/add one in your profile/i)).not.toBeInTheDocument()
  })

  it('shows the verified organization name for a public reservation', () => {
    renderDetailsStep({ reservingAs: 'College of Arts and Sciences', publicReservation: true })

    expect(screen.getByText('College of Arts and Sciences')).toBeInTheDocument()
    expect(screen.queryByText(/add one in your profile/i)).not.toBeInTheDocument()
  })

  it('accepts positive whole numbers only for expected participants', () => {
    // The step is fully controlled; a tiny holder supplies the state the
    // wizard page would, so typed values actually stick.
    function StatefulDetailsStep(props: React.ComponentProps<typeof DetailsStep>) {
      const [details, setDetails] = useState(props.details)
      return <DetailsStep {...props} details={details} onDetailsChange={setDetails} />
    }
    render(<StatefulDetailsStep {...detailsStepProps()} />)

    const input = screen.getByLabelText('Expected participants')

    // Browser-level config steers entry toward whole numbers; reservationFieldErrors
    // remains the enforcement so decimals typed into the field can never be submitted.
    expect(input).toHaveAttribute('type', 'number')
    expect(input).toHaveAttribute('min', '1')
    expect(input).toHaveAttribute('step', '1')

    fireEvent.change(input, { target: { value: '25' } })
    fireEvent.blur(input)
    expect(input).toHaveAttribute('aria-invalid', 'false')

    const invalidCases: Array<[string, string]> = [
      ['2.5', 'Enter a whole number of at least 1.'],
      ['-5', 'Enter a whole number of at least 1.'],
      ['0', 'Enter a whole number of at least 1.'],
      // Letters are rejected by the number input itself, which reports an
      // empty value — so the required message is the one that surfaces.
      ['abc', 'Expected participants is required.'],
      ['', 'Expected participants is required.'],
    ]
    for (const [value, message] of invalidCases) {
      fireEvent.change(input, { target: { value } })
      fireEvent.blur(input)
      expect(screen.getByText(message)).toBeInTheDocument()
      expect(input).toHaveAttribute('aria-invalid', 'true')
    }
  })

  it('renders schedule-checked suggestions as optional Add/Ignore actions', () => {
    const { props } = renderDetailsStep()

    expect(screen.getByText('Presentation Projector')).toBeInTheDocument()
    expect(screen.getByText(/Needs 1 × unit · 2 available for this schedule/)).toBeInTheDocument()
    fireEvent.click(screen.getByRole('button', { name: 'Add' }))
    fireEvent.click(screen.getByRole('button', { name: 'Ignore' }))
    expect(props.onToggleSuggestion).toHaveBeenCalledWith(21, 1, 2)
    expect(props.onIgnoreSuggestion).toHaveBeenCalledWith(21)
  })

  it('shows a shortage for partial stock and lets a selected suggestion be adjusted or removed', () => {
    const warning = 'Only 2 of the recommended 3 units are currently available.'
    const { props } = renderDetailsStep({
      items: { 21: 1 },
      suggestions: [
        { ...suggestion, quantity: 3, recommended: 2, available: 2, status: 'PARTIAL', warning },
      ],
    })

    expect(screen.getByText('Added · 1')).toBeInTheDocument()
    expect(screen.getByText('Limited stock')).toBeInTheDocument()
    expect(screen.getByText(warning)).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Add' })).not.toBeInTheDocument()

    fireEvent.click(screen.getByRole('button', { name: 'Increase Presentation Projector quantity' }))
    expect(props.onQuantity).toHaveBeenCalledWith(21, 2, 2)
    fireEvent.click(screen.getByRole('button', { name: 'Remove' }))
    expect(props.onQuantity).toHaveBeenCalledWith(21, 0, 2)
  })

  it('keeps recommended and already-selected equipment out of Other equipment', () => {
    const { rerender, props } = renderDetailsStep({
      equipment: [
        resource(21, 'Presentation Projector'),
        resource(22, 'LED Wall'),
        resource(23, 'Plastic Chairs'),
      ],
      recommendedIds: new Set([21]),
      items: { 23: 2 },
    })

    fireEvent.click(screen.getByRole('button', { name: 'Add other equipment' }))

    expect(screen.getByRole('button', { name: 'View details of LED Wall' })).toBeInTheDocument()
    expect(
      screen.queryByRole('button', { name: 'View details of Presentation Projector' }),
    ).not.toBeInTheDocument()
    expect(
      screen.queryByRole('button', { name: 'View details of Plastic Chairs' }),
    ).not.toBeInTheDocument()
    expect(screen.getByText('Selected equipment')).toBeInTheDocument()

    // No longer recommended → the resource returns to Other equipment.
    rerender(<DetailsStep {...props} recommendedIds={new Set()} />)
    expect(
      screen.getByRole('button', { name: 'View details of Presentation Projector' }),
    ).toBeInTheDocument()
  })

  it('explains when equipment is reserved during the selected schedule', () => {
    renderDetailsStep({
      equipment: [
        {
          ...resource(22, 'LED Wall'),
          total_quantity: 1,
          availability: {
            total: 1,
            available: 0,
            reserved: 1,
            under_maintenance: 0,
            status: 'UNAVAILABLE',
          },
        },
      ],
    })

    fireEvent.click(screen.getByRole('button', { name: 'Add other equipment' }))

    expect(screen.getByText(/reserved for this schedule/)).toBeInTheDocument()
  })

  it('does not report a count from another schedule before the times are chosen', () => {
    renderDetailsStep({
      scheduleComplete: false,
      equipment: [
        {
          ...resource(22, 'LED Wall'),
          total_quantity: 1,
          availability: {
            total: 1,
            available: 0,
            reserved: 1,
            under_maintenance: 0,
            status: 'UNAVAILABLE',
          },
        },
      ],
    })

    fireEvent.click(screen.getByRole('button', { name: 'Add other equipment' }))

    expect(
      screen.getAllByText('Choose your date and time to see availability.').length,
    ).toBeGreaterThan(0)
    expect(screen.queryByText(/0 of 1 package available/)).not.toBeInTheDocument()
  })

  it('asks the requester to complete event details before showing recommendations', () => {
    renderDetailsStep({ suggestions: [], suggestionsMissingDetails: ['event type', 'expected participants'] })

    expect(
      screen.getByText(/Add the event type and expected participants to see recommended equipment/),
    ).toBeInTheDocument()
    expect(screen.queryByText(/No matching available equipment/)).not.toBeInTheDocument()
  })

  it('shows the event approval letter as an optional internal-only field', () => {
    renderDetailsStep({ showApprovalLetter: true })

    expect(screen.getByLabelText('Upload approval letter image')).toBeInTheDocument()
    expect(screen.getByText(/Optional. You can upload your signed event approval letter now/)).toBeInTheDocument()
    expect(screen.queryByText(/Required for internal reservations/)).not.toBeInTheDocument()
  })

  it('does not block the step when no approval letter is attached', () => {
    renderDetailsStep({ showApprovalLetter: true, showAllErrors: true })

    expect(
      screen.queryByText('Upload an Event Approval Letter for this internal reservation.'),
    ).not.toBeInTheDocument()
    expect(screen.getByLabelText('Event name')).toBeInTheDocument()
  })

  it('hides the event approval letter for external reservations and shows it again for internal ones', () => {
    const { rerender, props } = renderDetailsStep({ showApprovalLetter: false })

    expect(screen.queryByLabelText('Upload approval letter image')).not.toBeInTheDocument()
    expect(screen.queryByText(/Optional. You can upload your signed/)).not.toBeInTheDocument()

    rerender(<DetailsStep {...props} showApprovalLetter />)

    expect(screen.getByLabelText('Upload approval letter image')).toBeInTheDocument()
  })

  it('shows the uploaded-file preview and removes it through the existing callback', () => {
    vi.stubGlobal('URL', {
      createObjectURL: vi.fn(() => 'blob:approval-preview'),
      revokeObjectURL: vi.fn(),
    })
    const file = new File(['signed approval'], 'approval-letter.png', { type: 'image/png' })
    const onApprovalLetterFile = vi.fn()
    renderDetailsStep({
      approvalLetterFile: file,
      onApprovalLetterFile,
    })

    expect(screen.getByAltText('Selected event approval letter preview')).toHaveAttribute(
      'src',
      'blob:approval-preview',
    )
    fireEvent.click(screen.getByRole('button', { name: 'Remove file' }))
    expect(onApprovalLetterFile).toHaveBeenCalledWith(null)
  })
})
