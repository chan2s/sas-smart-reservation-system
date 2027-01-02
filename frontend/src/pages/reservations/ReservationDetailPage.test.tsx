import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  cleanup,
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from '@testing-library/react'
import { ApiError } from '@/lib/api'
import type { ReservationDetail } from '@/lib/types'

const state = vi.hoisted(() => ({
  mutateAsync: vi.fn(),
  paymentMutate: vi.fn(),
  retryMutate: vi.fn(),
  refetch: vi.fn(),
  toast: vi.fn(),
  reservation: null as unknown as ReservationDetail,
  isError: false,
  error: null as unknown,
  routeId: '7',
  isStaff: true,
  isViewOnly: false,
}))

vi.mock('react-router-dom', () => ({
  Link: ({ children, to }: { children: React.ReactNode; to: string }) => (
    <a href={to}>{children}</a>
  ),
  useNavigate: () => vi.fn(),
  useParams: () => ({ id: state.routeId }),
}))

vi.mock('@/hooks/queries', () => ({
  useReservation: () => ({
    data: state.reservation,
    isLoading: false,
    isError: state.isError,
    error: state.error,
    refetch: state.refetch,
  }),
  useReservationAction: () => ({
    mutateAsync: state.mutateAsync,
    mutate: vi.fn(),
    isPending: false,
  }),
  useRetryApprovalEmail: () => ({
    mutate: state.retryMutate,
    isPending: false,
  }),
  useRetryConfirmationEmail: () => ({ mutate: vi.fn(), isPending: false }),
  useRetryApprovalDocument: () => ({ mutate: vi.fn(), isPending: false }),
  useResendApprovalEmail: () => ({ mutate: vi.fn(), isPending: false }),
  useUpdateReservationPayment: () => ({ mutateAsync: state.paymentMutate, isPending: false }),
  useUploadApprovalLetterImage: () => ({ mutate: vi.fn(), isPending: false }),
}))

vi.mock('@/hooks/useAuth', () => ({
  useAuth: () => ({
    user: { id: 1, role: 'ADMIN' },
    isStaff: state.isStaff,
    isViewOnly: state.isViewOnly,
  }),
}))

vi.mock('@/components/ui/Toast', () => ({
  useToast: () => ({ toast: state.toast }),
}))

vi.mock('@/lib/api', () => ({
  ApiError: class ApiError extends Error {
    status: number
    data: unknown
    constructor(status: number, message: string, data?: unknown) {
      super(message)
      this.status = status
      this.data = data
    }
  },
  api: { fileUrl: vi.fn(), downloadFile: vi.fn() },
  endpoints: { reservationApprovalLetterFile: vi.fn() },
  apiErrorMessage: (error: unknown, fallback: string) =>
    error instanceof Error && error.message ? error.message : fallback,
}))

import { ReservationDetailPage } from './ReservationDetailPage'

/** A representative reservation response returned for a staff viewer. */
function reservation(overrides: Partial<ReservationDetail> = {}): ReservationDetail {
  return {
    id: 7,
    reservation_id: 'GSU-2026-00007',
    event_name: 'Science Fair',
    event_type: 'ACADEMIC',
    event_type_label: 'Academic',
    requester_type: 'CAMPUS',
    requester_type_label: 'Campus User',
    organization: '',
    affiliation: '',
    affiliation_label: '',
    organization_code: '',
    organization_type: '',
    organization_type_label: '',
    expected_participants: 50,
    contact_person: '',
    contact_email: 'maria@school.edu',
    requester_email: 'maria@school.edu',
    contact_phone: null,
    created_by_name: '',
    special_requirements: '',
    facility: 'Reminder Hall',
    facility_id: 1,
    facility_type: 'AVR',
    requester: 'Maria Santos',
    requester_id: 2,
    date: '2026-10-17',
    start_time: '09:00:00',
    end_time: '11:00:00',
    status: 'APPROVED',
    status_label: 'Approved',
    status_reason: '',
    rebooked_from: null,
    rebooked_from_reference: '',
    check_in_open_time: '2026-10-17T06:00:00+08:00',
    check_in_window_open: true,
    can_cancel: false,
    cancellation_reason: null,
    can_edit: false,
    changes_requested: false,
    checked_in_at: null,
    checked_out_at: null,
    resources: [],
    estimated_total: '0.00',
    fees: [],
    approval_email_status: '',
    approval_email_status_label: '',
    generated_approval_status: 'NOT_STARTED',
    generated_approval_status_label: 'Not generated',
    generated_approval_error: '',
    generated_approval_at: null,
    gso_routing_letter_available: false,
    gso_routing_letter_generated_at: null,
    cas_routing_letter_available: false,
    cas_routing_letter_generated_at: null,
    approval_pdf_available: false,
    approval_docx_available: false,
    approval_email_sent_at: null,
    approval_email_attempts: 0,
    approval_email_last_error: '',
    approval_document_status: 'NOT_REQUIRED',
    approval_document_status_label: 'Not required for this reservation',
    created_at: '2026-10-10T09:00:00+08:00',
    description: '',
    purpose: '',
    notes: '',
    rejection_reason: '',
    checkin_code: '00000000-0000-0000-0000-000000000007',
    early_check_in_override: false,
    approved_by_name: 'Admin User',
    approved_at: '2026-10-10T09:00:00+08:00',
    reminder_sent_at: null,
    items: [],
    events: [],
    inspection: null,
    rescheduled_to: null,
    availability: {
      ok: true,
      facility: {
        id: 1,
        name: 'Reminder Hall',
        status: 'OPERATIONAL',
        available: true,
        operating_hours: null,
        conflicts: [],
      },
      items: [],
      problems: [],
    },
    ...overrides,
  }
}

function renderPage() {
  return render(<ReservationDetailPage />)
}

beforeEach(() => {
  state.mutateAsync = vi.fn()
  state.paymentMutate = vi.fn()
  state.retryMutate = vi.fn()
  state.refetch = vi.fn(async () => ({ data: state.reservation }))
  state.toast = vi.fn()
  state.isStaff = true
  state.isViewOnly = false
  state.isError = false
  state.error = null
  state.routeId = '7'
  state.reservation = reservation()
})

afterEach(cleanup)

describe('ReservationDetailPage routing letters', () => {
  it('shows separate GSU and CAS letters when the backend reports them', () => {
    state.reservation = reservation({
      gso_routing_letter_available: true,
      gso_routing_letter_generated_at: '2026-10-10T09:00:00+08:00',
      cas_routing_letter_available: true,
      cas_routing_letter_generated_at: '2026-10-10T09:00:00+08:00',
    })
    renderPage()

    expect(screen.getByText('Routing Letters')).toBeInTheDocument()
    expect(screen.getByText('GSU Routing Letter')).toBeInTheDocument()
    expect(screen.getByText('CAS Routing Letter')).toBeInTheDocument()
    expect(screen.getByText('Permission to use the Sound System')).toBeInTheDocument()
    expect(screen.getByText(/Permission to use the LED Wall/)).toBeInTheDocument()
  })

  it('hides the routing letter card when no equipment letter applies', () => {
    renderPage()
    expect(screen.queryByText('Routing Letters')).not.toBeInTheDocument()
  })

  it('shows the CAS letter to the requesting account without the GSU letter', () => {
    state.isStaff = false
    state.reservation = reservation({
      cas_routing_letter_available: true,
      cas_routing_letter_generated_at: '2026-10-10T09:00:00+08:00',
    })
    renderPage()

    expect(screen.getByText('Routing Letters')).toBeInTheDocument()
    expect(screen.getByText('CAS Routing Letter')).toBeInTheDocument()
    expect(screen.queryByText('GSU Routing Letter')).not.toBeInTheDocument()
    expect(
      screen.getByRole('button', { name: 'Download CAS Routing Letter' }),
    ).toBeInTheDocument()
  })
})

describe('ReservationDetailPage direct editing access', () => {
  it('offers the no-OTP edit form to authorized GSU staff for eligible reservations', () => {
    state.reservation = reservation({ status: 'PENDING', can_edit: true })
    renderPage()
    fireEvent.click(screen.getByRole('button', { name: /more/i }))
    expect(screen.getByRole('menuitem', { name: 'Edit Reservation' })).toBeTruthy()
  })

  it('does not expose the admin edit action to a non-staff viewer', () => {
    state.isStaff = false
    state.reservation = reservation({ status: 'PENDING', can_edit: true })
    renderPage()
    expect(screen.queryByRole('button', { name: /more/i })).toBeNull()
  })
})

describe('ReservationDetailPage approval email status', () => {
  it.each([
    ['NOT_SENT', 'Not sent'],
    ['SENT', 'Sent'],
    ['FAILED', 'Failed'],
  ])('shows the backend delivery state %s as %s', (status, label) => {
    state.reservation = reservation({
      approval_email_status: status,
      approval_email_status_label: label,
    })
    renderPage()

    expect(screen.getByText('Approval email')).toBeTruthy()
    expect(screen.getAllByText(label).length).toBeGreaterThan(0)
  })

  it('offers a resend when the approval email was never sent', () => {
    state.reservation = reservation({
      approval_email_status: 'NOT_SENT',
      approval_email_status_label: 'Not sent',
    })
    renderPage()

    fireEvent.click(screen.getByRole('button', { name: /resend email/i }))
    expect(state.retryMutate).toHaveBeenCalled()
  })

  it('does not offer a resend once the email was sent', () => {
    state.reservation = reservation({
      approval_email_status: 'SENT',
      approval_email_status_label: 'Sent',
    })
    renderPage()

    expect(screen.queryByRole('button', { name: /resend email/i })).toBeNull()
  })
})

describe('ReservationDetailPage external approval letter', () => {
  it('shows staff preview, PDF/DOCX downloads, generation state, and explicit resend', () => {
    state.reservation = reservation({
      requester_type: 'EXTERNAL',
      generated_approval_status: 'GENERATED',
      generated_approval_status_label: 'Generated',
      approval_pdf_available: true,
      approval_docx_available: true,
      approval_email_attempts: 1,
      approval_email_status: 'SENT',
      approval_email_status_label: 'Sent',
    })
    renderPage()

    expect(screen.getByRole('button', { name: 'Download Approval Letter' })).toBeTruthy()
    expect(screen.getByRole('button', { name: 'Preview PDF' })).toBeTruthy()
    expect(screen.getByRole('button', { name: 'Download DOCX' })).toBeTruthy()
    expect(screen.getByRole('button', { name: 'Resend Approval Email' })).toBeTruthy()
    expect(screen.getByText('Generated')).toBeTruthy()
  })
})

describe('ReservationDetailPage revision request', () => {
  function openMoreMenu() {
    fireEvent.click(screen.getByRole('button', { name: /more/i }))
  }

  function revisionButton() {
    return screen.queryByRole('menuitem', { name: /send revision request/i })
  }

  beforeEach(() => {
    state.reservation = reservation({ status: 'PENDING', status_label: 'Pending' })
  })

  it('renames the action and opens the revision dialog', () => {
    renderPage()
    openMoreMenu()

    expect(revisionButton()).toBeTruthy()
    expect(screen.queryByRole('button', { name: /request changes/i })).toBeNull()

    fireEvent.click(revisionButton() as HTMLElement)
    const dialog = screen.getByRole('dialog', { name: 'Send Revision Request' })
    expect(dialog).toBeTruthy()

    const email = within(dialog).getByLabelText(
      "Requester's email address",
    ) as HTMLInputElement
    expect(email.value).toBe('maria@school.edu')
    expect(email.readOnly).toBe(true)

    const subject = within(dialog).getByLabelText('Email subject') as HTMLInputElement
    expect(subject.value).toBe('Action Required: Reservation Revision – GSU-2026-00007')
    expect(within(dialog).getByLabelText('Message to the requester')).toBeTruthy()
    expect(within(dialog).getByRole('button', { name: 'Cancel' })).toBeTruthy()
    expect(
      (within(dialog).getByRole('button', { name: 'Send Email' }) as HTMLButtonElement)
        .disabled,
    ).toBe(true)
  })

  it('sends the editable subject and message and reports success', async () => {
    state.mutateAsync.mockResolvedValue({
      revision_email_sent: true,
      revision_email_detail: 'Revision request email sent to maria@school.edu.',
    })
    renderPage()
    openMoreMenu()

    fireEvent.click(revisionButton() as HTMLElement)
    const dialog = screen.getByRole('dialog', { name: 'Send Revision Request' })

    fireEvent.change(within(dialog).getByLabelText('Email subject'), {
      target: { value: 'Room layout revision' },
    })
    fireEvent.change(within(dialog).getByLabelText('Message to the requester'), {
      target: { value: 'Please adjust the end time to 5:00 PM.' },
    })
    fireEvent.click(within(dialog).getByRole('button', { name: 'Send Email' }))

    await waitFor(() =>
      expect(state.mutateAsync).toHaveBeenCalledWith({
        action: 'request_changes',
        body: {
          subject: 'Room layout revision',
          message: 'Please adjust the end time to 5:00 PM.',
        },
      }),
    )
    await waitFor(() =>
      expect(state.toast).toHaveBeenCalledWith(
        'Revision request email sent to maria@school.edu.',
      ),
    )
    await waitFor(() =>
      expect(
        screen.queryByRole('dialog', { name: 'Send Revision Request' }),
      ).toBeNull(),
    )
  })

  it('keeps the dialog open and reports a delivery failure', async () => {
    state.mutateAsync.mockResolvedValue({
      revision_email_sent: false,
      revision_email_detail:
        'Revision request recorded, but the email could not be sent. Please try again.',
    })
    renderPage()
    openMoreMenu()

    fireEvent.click(revisionButton() as HTMLElement)
    const dialog = screen.getByRole('dialog', { name: 'Send Revision Request' })
    fireEvent.change(within(dialog).getByLabelText('Message to the requester'), {
      target: { value: 'Please add two more tables.' },
    })
    fireEvent.click(within(dialog).getByRole('button', { name: 'Send Email' }))

    await waitFor(() =>
      expect(state.toast).toHaveBeenCalledWith(
        'Revision request recorded, but the email could not be sent. Please try again.',
        'error',
      ),
    )
    expect(
      screen.getByRole('dialog', { name: 'Send Revision Request' }),
    ).toBeTruthy()
  })

  it('shows the backend error and keeps the dialog open when sending fails', async () => {
    state.mutateAsync.mockRejectedValue(
      new ApiError(400, 'A revision request message is required.'),
    )
    renderPage()
    openMoreMenu()

    fireEvent.click(revisionButton() as HTMLElement)
    const dialog = screen.getByRole('dialog', { name: 'Send Revision Request' })
    fireEvent.change(within(dialog).getByLabelText('Message to the requester'), {
      target: { value: 'Please revise.' },
    })
    fireEvent.click(within(dialog).getByRole('button', { name: 'Send Email' }))

    await waitFor(() =>
      expect(state.toast).toHaveBeenCalledWith(
        'A revision request message is required.',
        'error',
      ),
    )
    expect(
      screen.getByRole('dialog', { name: 'Send Revision Request' }),
    ).toBeTruthy()
  })
})

describe('ReservationDetailPage payment summary', () => {
  it('displays the backend remaining downpayment and remaining balance separately', () => {
    state.reservation = reservation({
      requester_type: 'EXTERNAL',
      requester_type_label: 'External Organization',
      payment: {
        payment_type: 'DOWN_PAYMENT',
        payment_type_label: 'Down Payment',
        total_amount: '25450.00',
        down_payment_amount: '12725.00',
        required_amount: '12725.00',
        amount_paid: '5000.00',
        remaining_downpayment: '7725.00',
        remaining_balance: '20450.00',
        status: 'PARTIALLY_PAID',
        status_label: 'Partially Paid',
        is_configured: true,
        is_outstanding: true,
        approval_warning: 'Outstanding payment.',
      },
    })
    renderPage()

    const cards = screen.getAllByText('Remaining downpayment').length
    expect(cards).toBeGreaterThan(0)
    expect(screen.getAllByText('Remaining balance').length).toBeGreaterThan(0)
    expect(screen.getByText('₱7,725.00')).toBeInTheDocument()
    expect(screen.getAllByText('₱20,450.00').length).toBeGreaterThan(0)
  })
})

