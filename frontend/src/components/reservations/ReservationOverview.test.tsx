import { render, screen, within } from '@testing-library/react'
import { describe, expect, it } from 'vitest'
import { ReservationOverview } from './ReservationOverview'
import type { BookerLookupDetails } from '@/lib/types'

const details: BookerLookupDetails = {
  organization_id: 27,
  organization_name: 'College of Arts and Sciences',
  organization_type: 'INTERNAL',
  contact_person: 'Returning representative',
  contact_email: 'representative@example.com',
  contact_phone: '+639123456789',
  reservation_summary: {
    total: 1,
    pending: 1,
    approved: 0,
    completed: 0,
    rejected: 0,
  },
  recent_reservations: [
    {
      id: 81,
      reservation_id: 'GSU-2026-00081',
      event_name: 'Internal history event',
      purpose: 'A recent reservation',
      date: '2026-12-15',
      created_at: '2026-12-01T09:00:00Z',
      status: 'PENDING',
      facility__name: 'Test Hall',
    },
  ],
  pending_reservations: [
    {
      id: 81,
      reservation_id: 'GSU-2026-00081',
      event_name: 'Internal history event',
      date: '2026-12-15',
      created_at: '2026-12-01T09:00:00Z',
      status: 'PENDING',
      facility__name: 'Test Hall',
    },
  ],
}

describe('ReservationOverview', () => {
  it('shows pending reservations in both the exclusive summary and history', () => {
    render(<ReservationOverview details={details} />)

    const summary = screen.getByRole('region', { name: 'Organization Reservation Overview' })
    const pendingCard = screen.getByText('Pending', { selector: 'p' }).parentElement

    expect(within(summary).getAllByText('Internal history event')).toHaveLength(2)
    expect(pendingCard).not.toBeNull()
    expect(within(pendingCard as HTMLElement).getByText('1')).toBeInTheDocument()
    expect(screen.queryByText('No reservations yet')).not.toBeInTheDocument()
    expect(screen.queryByText('No reservation history found for this organization.')).not.toBeInTheDocument()
  })
})
