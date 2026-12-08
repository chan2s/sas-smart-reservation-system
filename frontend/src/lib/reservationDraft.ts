import type {
  CreateReservationPayload,
  ResubmitReservationPayload,
} from '@/lib/api'
import type { CampusUserOption, EventType, RequesterType, ReservationDetail } from '@/lib/types'

/**
 * Draft state + wire adapter for the "New reservation" wizard.
 *
 * The wizard collects a much smaller set of event details than the API has
 * historically accepted (see EventDetailsDraft). The draft below is the single
 * shape the wizard works with; {@link toCreateReservationPayload} adapts it to
 * the current backend contract so no backend change is required to ship this.
 */

// ---------------------------------------------------------------------------
// Draft shape
// ---------------------------------------------------------------------------

/** The five Event Details fields the wizard collects (Goal 1). */
export interface EventDetailsDraft {
  eventName: string
  /** '' until the requester picks a type — the select shows "Select type". */
  eventType: EventType | ''
  /** Raw input value — kept as a string so the field can be cleared while typing. */
  expectedParticipants: string
  /** Combines the old "Event purpose" and "Description" fields. */
  purpose: string
  /** Combines the old "Special requirements" and "Notes for GSU staff" fields. */
  staffNotes: string
}

/** Contact person — name plus a Philippine mobile number. */
export interface ContactDraft {
  name: string
  phone: string
}

/**
 * Requester prefill for a rebook wizard.
 *
 * Rebooking an expired reservation creates a NEW reservation; the requester
 * and (for external bookings) the organization/contact block are carried over
 * so an administrator does not have to re-enter them.
 */
export interface RebookRequesterSeed {
  type: 'CAMPUS' | 'EXTERNAL'
  /** Campus: the original requester account. */
  user?: CampusUserOption
  /** External: the original organization + contact details. */
  external?: ExternalRequesterDraft
}

export interface WizardDraft {
  /**
   * Stable key for an administrator's reservation submission. It survives a
   * refresh/retry mid-wizard so the backend can return the reservation that
   * was already created instead of creating a second one (and emailing its
   * approval letter twice).
   */
  submissionKey?: string
  facilityId: number | null
  /** ISO `yyyy-MM-dd`, or '' when no date is chosen yet. */
  dateISO: string
  startTime: string
  endTime: string
  details: EventDetailsDraft
  contact: ContactDraft
  items: Record<number, number>
  operatorSelections: Record<number, boolean>
  /** Equipment ids the requester touched — suggestions never overwrite these. */
  userEditedItems: number[]
  /** Step key, so a refresh restores the step too (indices differ for staff). */
  stepKey: string
  /** Set when this wizard was opened to rebook an expired reservation. */
  rebookedFromId?: number | null
  /** Requester to preselect when rebooking (staff-created reservations). */
  rebooker?: RebookRequesterSeed | null
  /**
   * Set when this wizard revises an EXISTING reservation that is awaiting
   * review (the edit/resubmit flow). Distinct from rebookedFromId: an edit
   * modifies the reservation in place, a rebook creates a new one.
   */
  editingReservationId?: number | null
  /** The administrator's outstanding change request, shown at the top. */
  changeRequest?: { message: string; by: string; at: string } | null
  /** Requester context of the reservation being edited (display/pricing only). */
  editRequesterType?: RequesterType | null
  /** Organization snapshot of the reservation being edited (display only). */
  editOrganization?: string
  /**
   * Public booker organization state, preserved across a mid-wizard refresh
   * (and restored only for the same requester type, so an internal selection
   * can never leak into an external request or vice versa).
   */
  publicRequester?: PublicRequesterDraft | null
}

/** Public-flow organization selection kept alongside the rest of the draft. */
export interface PublicRequesterDraft {
  requesterType: 'CAMPUS' | 'EXTERNAL'
  /** Registered internal organization id ('' until one is selected). */
  internalOrganizationId: string
  external: ExternalRequesterDraft
}

export const EVENT_NAME_MAX = 80
export const PURPOSE_MAX = 150

export const EMPTY_DETAILS: EventDetailsDraft = {
  eventName: '',
  eventType: '',
  expectedParticipants: '',
  purpose: '',
  staffNotes: '',
}

/** A random key for one administrator submission intent. */
export function newSubmissionKey(): string {
  const cryptoApi = globalThis.crypto
  if (cryptoApi && typeof cryptoApi.randomUUID === 'function') {
    return cryptoApi.randomUUID()
  }
  return `submission-${Date.now()}-${Math.random().toString(36).slice(2, 10)}`
}

export function emptyDraft(): WizardDraft {
  return {
    facilityId: null,
    dateISO: '',
    startTime: '',
    endTime: '',
    details: EMPTY_DETAILS,
    contact: { name: '', phone: '' },
    items: {},
    operatorSelections: {},
    userEditedItems: [],
    stepKey: 'facility',
    rebookedFromId: null,
    rebooker: null,
    publicRequester: null,
  }
}

/**
 * Build the wizard draft for a rebook / "request new schedule".
 *
 * Everything that identifies the event is carried over EXCEPT the schedule:
 * the date and times are intentionally blank so a human always picks a new,
 * still-available slot (the backend revalidates facility, resources, and
 * organization rules on submit). The expired reservation itself is never
 * modified — only referenced through `rebookedFromId`.
 */
export function draftFromReservation(
  reservation: ReservationDetail,
  { staff }: { staff: boolean },
): WizardDraft {
  const items: Record<number, number> = {}
  const operatorSelections: Record<number, boolean> = {}
  for (const item of reservation.items) {
    items[item.equipment_id] = item.quantity
    if (item.operator_requested != null) {
      operatorSelections[item.equipment_id] = item.operator_requested
    }
  }

  const isExternal = reservation.requester_type === 'EXTERNAL'
  const requester: RebookRequesterSeed | null = isExternal
    ? {
        type: 'EXTERNAL',
        external: {
          organization: reservation.organization || '',
          organization_type: reservation.organization_type || 'OTHER',
          contact_person: reservation.contact_person || '',
          contact_email: reservation.contact_email || '',
        },
      }
    : staff
      ? {
          type: 'CAMPUS',
          // Filled in by the wizard from the campus-user directory (the id is
          // all this draft needs to carry).
          user: {
            id: reservation.requester_id ?? 0,
            display_name: reservation.requester,
            username: '',
            email: reservation.contact_email || '',
            organization: reservation.organization || '',
            role: 'REQUESTER',
          },
        }
      : { type: 'CAMPUS' }

  return {
    facilityId: reservation.facility_id,
    dateISO: '',
    startTime: '',
    endTime: '',
    details: {
      eventName: reservation.event_name,
      eventType: reservation.event_type,
      expectedParticipants: String(reservation.expected_participants || ''),
      purpose: reservation.purpose || '',
      staffNotes: reservation.notes || '',
    },
    contact: {
      name: reservation.contact_person || reservation.requester || '',
      phone: reservation.contact_phone || '',
    },
    items,
    operatorSelections,
    userEditedItems: Object.keys(items).map(Number),
    stepKey: 'facility',
    rebookedFromId: reservation.id,
    rebooker: requester,
  }
}

/**
 * Build the wizard draft for editing a reservation that is awaiting review.
 *
 * Unlike a rebook, the schedule IS carried over — the requester adjusts the
 * existing booking in place (e.g. move the end time from 6:00 PM to 5:00 PM)
 * rather than choosing a fresh slot. Every existing value is preserved:
 * resources and quantities (marked user-edited so suggestions never
 * overwrite them), contact details, and the organization snapshot. The
 * An administrator's latest change request, when present, travels with the
 * draft so the edit form can display it at the top.
 */
export function draftForReservationEdit(
  reservation: ReservationDetail,
): WizardDraft {
  const items: Record<number, number> = {}
  const operatorSelections: Record<number, boolean> = {}
  for (const item of reservation.items) {
    items[item.equipment_id] = item.quantity
    if (item.operator_requested != null) {
      operatorSelections[item.equipment_id] = item.operator_requested
    }
  }

  // The outstanding change request — the latest CHANGES_REQUESTED event
  // (the timeline is append-only, so the last match wins).
  const changeRequest = [...reservation.events]
    .reverse()
    .find((event) => event.event_type === 'CHANGES_REQUESTED')

  return {
    facilityId: reservation.facility_id,
    dateISO: reservation.date,
    startTime: reservation.start_time.slice(0, 5),
    endTime: reservation.end_time.slice(0, 5),
    details: {
      eventName: reservation.event_name,
      eventType: reservation.event_type,
      expectedParticipants: String(reservation.expected_participants || ''),
      purpose: reservation.purpose || '',
      staffNotes: reservation.notes || '',
    },
    contact: {
      name: reservation.contact_person || reservation.requester || '',
      phone: reservation.contact_phone || '',
    },
    items,
    operatorSelections,
    userEditedItems: Object.keys(items).map(Number),
    stepKey: 'facility',
    rebookedFromId: null,
    rebooker: null,
    editingReservationId: reservation.id,
    changeRequest: changeRequest
      ? {
          message: changeRequest.message,
          by: changeRequest.actor_name,
          at: changeRequest.created_at,
        }
      : null,
    editRequesterType: reservation.requester_type,
    editOrganization: reservation.organization || '',
  }
}

export interface PublicReservationEditDetails {
  id: number
  requester_type: RequesterType
  organization: string
  facility_id: number
  date: string
  start_time: string
  end_time: string
  event_name: string
  event_type: EventType
  purpose: string
  description: string
  expected_participants: number
  notes: string
  contact_person: string
  contact_phone: string | null
  items: { equipment_id: number; quantity: number; operator_requested: boolean | null }[]
}

/** Convert the deliberately limited public edit payload into the shared wizard draft. */
export function draftForPublicReservationEdit(
  reservation: PublicReservationEditDetails,
): WizardDraft {
  const items: Record<number, number> = {}
  const operatorSelections: Record<number, boolean> = {}
  for (const item of reservation.items) {
    items[item.equipment_id] = item.quantity
    if (item.operator_requested != null) operatorSelections[item.equipment_id] = item.operator_requested
  }
  return {
    facilityId: reservation.facility_id,
    dateISO: reservation.date,
    startTime: reservation.start_time.slice(0, 5),
    endTime: reservation.end_time.slice(0, 5),
    details: {
      eventName: reservation.event_name,
      eventType: reservation.event_type,
      expectedParticipants: String(reservation.expected_participants || ''),
      purpose: reservation.purpose || '',
      staffNotes: reservation.notes || '',
    },
    contact: { name: reservation.contact_person || '', phone: reservation.contact_phone || '' },
    items,
    operatorSelections,
    userEditedItems: Object.keys(items).map(Number),
    stepKey: 'facility',
    rebookedFromId: null,
    rebooker: null,
    editingReservationId: reservation.id,
    changeRequest: null,
    editRequesterType: reservation.requester_type,
    editOrganization: reservation.organization,
  }
}

// ---------------------------------------------------------------------------
// sessionStorage persistence (survives a refresh mid-wizard)
// ---------------------------------------------------------------------------

const DRAFT_KEY = 'sas:reservation-wizard-draft:v1'
const PUBLIC_DRAFT_KEY = 'sas:public-reservation-wizard-draft:v1'

export function loadDraft(publicFlow = false): WizardDraft | null {
  try {
    const raw = window.sessionStorage.getItem(publicFlow ? PUBLIC_DRAFT_KEY : DRAFT_KEY)
    if (!raw) return null
    const parsed = JSON.parse(raw) as Partial<WizardDraft>
    // Merge over a fresh draft so a draft written by an older build (or a
    // partially-written one) can never leave a field undefined.
    const base = emptyDraft()
    return {
      ...base,
      ...parsed,
      details: { ...base.details, ...(parsed.details ?? {}) },
      contact: { ...base.contact, ...(parsed.contact ?? {}) },
      items: parsed.items ?? {},
      operatorSelections: parsed.operatorSelections ?? {},
      userEditedItems: parsed.userEditedItems ?? [],
      // Normalize the public organization block field by field so a draft
      // written by an older build can never leave a value undefined.
      publicRequester: parsed.publicRequester
        ? {
            requesterType:
              parsed.publicRequester.requesterType === 'EXTERNAL' ? 'EXTERNAL' : 'CAMPUS',
            internalOrganizationId: parsed.publicRequester.internalOrganizationId ?? '',
            external: {
              organization: parsed.publicRequester.external?.organization ?? '',
              organization_type: parsed.publicRequester.external?.organization_type ?? 'SCHOOL',
              contact_person: parsed.publicRequester.external?.contact_person ?? '',
              contact_email: parsed.publicRequester.external?.contact_email ?? '',
            },
          }
        : null,
    }
  } catch {
    return null
  }
}

export function saveDraft(draft: WizardDraft, publicFlow = false): void {
  try {
    window.sessionStorage.setItem(publicFlow ? PUBLIC_DRAFT_KEY : DRAFT_KEY, JSON.stringify(draft))
  } catch {
    // A full or disabled sessionStorage must never break the wizard.
  }
}

export function clearDraft(publicFlow = false): void {
  try {
    window.sessionStorage.removeItem(publicFlow ? PUBLIC_DRAFT_KEY : DRAFT_KEY)
  } catch {
    // ignore
  }
}

// ---------------------------------------------------------------------------
// Field validation (no form library is used in this project — these are the
// lightweight schema the wizard renders and gates "Continue" on)
// ---------------------------------------------------------------------------

export type ReservationFieldKey =
  | 'eventName'
  | 'eventType'
  | 'expectedParticipants'
  | 'purpose'
  | 'contactName'
  | 'contactPhone'

/** Render + focus order of the validated fields. */
export const RESERVATION_FIELD_ORDER: ReservationFieldKey[] = [
  'eventName',
  'eventType',
  'expectedParticipants',
  'purpose',
  'contactName',
  'contactPhone',
]

/** DOM ids, shared by the inputs and the scroll-to-first-error behaviour. */
export const RESERVATION_FIELD_IDS: Record<ReservationFieldKey, string> = {
  eventName: 'event-name',
  eventType: 'event-type',
  expectedParticipants: 'expected-participants',
  purpose: 'event-purpose',
  contactName: 'contact-name',
  contactPhone: 'contact-phone',
}

/**
 * Normalise a Philippine mobile number for storage: spaces, dashes and
 * parentheses are removed and the `63…` form is rewritten as `+63…`.
 */
export function normalizePhone(value: string): string {
  const digits = value.replace(/[\s\-()]/g, '')
  if (/^639\d{9}$/.test(digits)) return `+${digits}`
  return digits
}

/** True for `09XXXXXXXXX` or `+639XXXXXXXXX` (after normalisation). */
export function isValidPhMobile(value: string): boolean {
  return /^09\d{9}$/.test(normalizePhone(value)) || /^\+639\d{9}$/.test(normalizePhone(value))
}

export function publicRequesterValidationErrors({
  requesterType,
  organizationId,
  organizationName,
  organizationType,
  contactEmail,
}: {
  requesterType: 'CAMPUS' | 'EXTERNAL'
  organizationId: string
  organizationName: string
  organizationType: string
  contactEmail: string
}): string[] {
  const errors: string[] = []
  if (requesterType === 'CAMPUS') {
    if (!organizationId) errors.push('Select your college, office, or unit.')
  } else {
    if (!organizationName.trim()) errors.push('Enter an external organization name.')
    if (!organizationType) errors.push('Select an external organization type.')
  }
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(contactEmail.trim())) {
    errors.push('Enter a valid contact email.')
  }
  return errors
}

/** Keep selected equipment within the inventory returned for the current schedule. */
export function clampItemsToAvailability(
  items: Record<number, number>,
  availableByEquipment: Record<number, number>,
): Record<number, number> {
  const clamped: Record<number, number> = {}
  for (const [rawId, quantity] of Object.entries(items)) {
    const id = Number(rawId)
    const available = availableByEquipment[id]
    if (!Number.isFinite(id) || available == null || available < 1) continue
    const nextQuantity = Math.min(quantity, available)
    if (nextQuantity > 0) clamped[id] = nextQuantity
  }
  return clamped
}

export function isPositiveInteger(value: string): boolean {
  return /^\d+$/.test(value.trim()) && Number(value) >= 1
}

export interface ReservationValidationInput {
  details: EventDetailsDraft
  contact: ContactDraft
  /** Capacity of the facility chosen in step 1 (0 when unknown). */
  capacity: number
  facilityName: string
}

/**
 * All field-level errors for the Details & Resources step. An empty object
 * means the step is valid; the wizard derives its Continue gate (and its
 * "what is missing" message) from this single source of truth.
 */
export function reservationFieldErrors({
  details,
  contact,
  capacity,
  facilityName,
}: ReservationValidationInput): Partial<Record<ReservationFieldKey, string>> {
  const errors: Partial<Record<ReservationFieldKey, string>> = {}

  if (!details.eventName.trim()) errors.eventName = 'Event name is required.'
  else if (details.eventName.length > EVENT_NAME_MAX)
    errors.eventName = `Keep the event name under ${EVENT_NAME_MAX} characters.`

  if (!details.eventType) errors.eventType = 'Select an event type.'

  const participants = details.expectedParticipants.trim()
  if (!participants) errors.expectedParticipants = 'Expected participants is required.'
  else if (!isPositiveInteger(participants))
    errors.expectedParticipants = 'Enter a whole number of at least 1.'
  else if (capacity > 0 && Number(participants) > capacity)
    // Deliberately an error, never a silent clamp: the requester must pick a
    // smaller number or a bigger facility.
    errors.expectedParticipants = `${facilityName || 'This facility'} seats ${capacity}. Choose a smaller number or another facility.`

  if (!details.purpose.trim()) errors.purpose = 'Purpose is required.'
  else if (details.purpose.length > PURPOSE_MAX)
    errors.purpose = `Keep the purpose under ${PURPOSE_MAX} characters.`

  if (!contact.name.trim()) errors.contactName = 'Contact name is required.'
  // The phone is required whenever the draft has none — i.e. the profile had
  // no number to prefill from (Goal 2).
  if (!contact.phone.trim()) errors.contactPhone = 'Phone number is required.'
  else if (!isValidPhMobile(contact.phone))
    errors.contactPhone = 'Use a PH mobile number: 09XXXXXXXXX or +639XXXXXXXXX.'

  return errors
}

/** Short labels used in the "complete these fields" summary message. */
const FIELD_LABELS: Record<ReservationFieldKey, string> = {
  eventName: 'Event name',
  eventType: 'Event type',
  expectedParticipants: 'Expected participants',
  purpose: 'Purpose',
  contactName: 'Contact name',
  contactPhone: 'Contact phone',
}

export function missingFieldLabels(
  errors: Partial<Record<ReservationFieldKey, string>>,
): string[] {
  return RESERVATION_FIELD_ORDER.filter((key) => errors[key]).map((key) => FIELD_LABELS[key])
}

// ---------------------------------------------------------------------------
// Wire adapter
// ---------------------------------------------------------------------------

export interface SubmitItems {
  equipment_id: number
  quantity: number
  operator?: boolean
}

/** Staff "reserve on behalf of an external organization" block. */
export interface ExternalRequesterDraft {
  organization: string
  organization_type: string
  contact_person: string
  contact_email: string
}

export interface SubmitReservationContext {
  /** Resolved items (operator opt-ins included). */
  items: SubmitItems[]
  /** Organization the reservation is for — derived from the account, never typed. */
  organization: string
  /** Public internal requests: the selected registered organization's id. */
  organizationId?: number
  /** Public requester email for account-free campus submissions. */
  contactEmail?: string
  /** Staff-only: create on behalf of another campus user. */
  requesterId?: number
  /** Staff-only: external requester block (replaces the campus fields). */
  external?: ExternalRequesterDraft
}

/**
 * Maps the slim wizard draft onto the current API payload.
 *
 * TODO(backend-migration): the API still exposes the legacy `description` and
 * `special_requirements` columns and a `contact_person` string. The form no
 * longer collects separate values for them, so they are submitted empty (or,
 * for `contact_person`, from the contact row). Once the backend drops those
 * columns this adapter can go away and the draft can be sent as-is.
 */
export function toCreateReservationPayload(
  draft: WizardDraft,
  { items, organization, organizationId, requesterId, external, contactEmail }: SubmitReservationContext,
): CreateReservationPayload {
  const base = {
    facility_id: draft.facilityId as number,
    date: draft.dateISO,
    start_time: draft.startTime,
    end_time: draft.endTime,
    event_name: draft.details.eventName.trim(),
    // Non-empty by the time Continue/Submit is enabled (see reservationFieldErrors).
    event_type: draft.details.eventType as EventType,
    // Merged into the single "Purpose" field — no duplicate value is sent.
    purpose: draft.details.purpose.trim(),
    description: '',
    expected_participants: Number(draft.details.expectedParticipants) || 0,
    // "Special requirements" was merged into "Notes for GSU staff".
    special_requirements: '',
    notes: draft.details.staffNotes.trim(),
    items,
  }

  // Only present when the wizard was opened from an expired reservation, so a
  // normal creation payload is byte-for-byte unchanged.
  const rebook = draft.rebookedFromId ? { rebooked_from_id: draft.rebookedFromId } : {}

  if (external) {
    return {
      ...base,
      // The external block owns the organization + contact details; the phone
      // collected for campus requesters does not apply here.
      organization: external.organization,
      organization_type: external.organization_type,
      contact_person: external.contact_person,
      contact_email: external.contact_email,
      contact_phone: normalizePhone(draft.contact.phone) || null,
      requester_type: 'EXTERNAL',
      ...(organizationId ? { organization_id: organizationId } : {}),
      ...rebook,
    }
  }

  return {
    ...base,
    organization,
    ...(organizationId ? { organization_id: organizationId } : {}),
    contact_person: draft.contact.name.trim(),
    contact_email: contactEmail,
    contact_phone: normalizePhone(draft.contact.phone) || null,
    ...(requesterId ? { requester_id: requesterId } : {}),
    ...rebook,
  }
}

/**
 * Maps the wizard draft onto the RESUBMIT payload (POST
 * /api/reservations/{id}/resubmit/). Narrower than the create payload by
 * design: no organization/requester/status fields — the backend resolves
 * identity from the stored reservation and never lets a resubmission move it
 * to another person, change its pricing context, or set a status. The
 * status stays PENDING server-side, so the reservation simply re-enters the
 * review queue.
 */
export function toResubmitPayload(
  draft: WizardDraft,
  { items }: { items: SubmitItems[] },
): ResubmitReservationPayload {
  return {
    facility_id: draft.facilityId as number,
    date: draft.dateISO,
    start_time: draft.startTime,
    end_time: draft.endTime,
    event_name: draft.details.eventName.trim(),
    // Non-empty by the time Continue/Submit is enabled (see reservationFieldErrors).
    event_type: draft.details.eventType as EventType,
    purpose: draft.details.purpose.trim(),
    expected_participants: Number(draft.details.expectedParticipants) || 0,
    notes: draft.details.staffNotes.trim(),
    contact_person: draft.contact.name.trim(),
    contact_phone: normalizePhone(draft.contact.phone) || null,
    items,
  }
}
