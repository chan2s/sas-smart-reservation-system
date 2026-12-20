import { render, screen } from '@testing-library/react'
import { describe, expect, it } from 'vitest'
import type { PricingQuote } from '@/lib/types'
import { PricingBreakdown } from './PricingBreakdown'

describe('PricingBreakdown extended operating hours', () => {
  it('shows the backend hours, rate, line amount, and payable total', () => {
    const pricing: PricingQuote = {
      requester_type: 'EXTERNAL',
      requester_type_label: 'External Organization',
      external: true,
      currency: 'PHP',
      facility_id: 1,
      duration_hours: '11',
      included_hours: '9',
      overtime_hours: '0',
      equipment_subtotal: '0.00',
      fees: [
        {
          fee_type: 'EXTENDED_HOURS',
          fee_type_label: 'Extended operating hours fee',
          description: 'Extended Operating Hours Fee',
          quantity: '2',
          unit: 'hour',
          unit_price: '650.00',
          subtotal: '1300.00',
        },
      ],
      total: '1300.00',
      reference_total: '1300.00',
      note: 'Estimate',
    }

    render(<PricingBreakdown pricing={pricing} />)

    expect(screen.getByText('Extended Operating Hours Fee')).toBeInTheDocument()
    expect(screen.getByText(/2 hours × ₱650\.00/)).toBeInTheDocument()
    expect(screen.getAllByText('₱1,300.00')).toHaveLength(2)
    expect(screen.getByText('Total amount payable')).toBeInTheDocument()
  })
})
