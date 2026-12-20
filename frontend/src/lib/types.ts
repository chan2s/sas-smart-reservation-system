// API types — mirror the Django REST serializers.

export type Role =
  | 'ADMIN'
  | 'STAFF'
  | 'REQUESTER'
  | 'ASSISTANT_CAMPUS_DIRECTOR_ADMIN_FINANCE'

/** Chatbot response — grounded answer from the rule-based pipeline. */
export interface ChatbotSuggestion {
  text: string
  action: string
}

export interface ChatbotResponse {
  message: string
  intent: string
  confidence?: 'high' | 'medium' | 'low'
  source: 'database' | 'knowledge' | 'hybrid' | 'help' | 'fallback'
  suggestions?: ChatbotSuggestion[]
  data?: {
    entities?: Record<string, unknown>
    refs?: Array<Record<string, unknown>>
  }
}

/** How a person is affiliated with NORSU. Blank = not yet chosen.
 *
 * `NORSU_STUDENT` and `NORSU_OFFICE` are retained for existing records only —
 * they are no longer offered on registration/onboarding and cannot be
 * submitted. Internal organizations are represented by an authorized
 * faculty/staff member, so new selections are limited to
 * `SelectableAffiliation`.
 */
export type Affiliation =
  | 'NORSU_STUDENT'
  | 'NORSU_FACULTY_STAFF'
  | 'NORSU_OFFICE'
  | 'EXTERNAL_ORGANIZATION'

/** Affiliations a user may newly choose. */
export type SelectableAffiliation = 'NORSU_FACULTY_STAFF' | 'EXTERNAL_ORGANIZATION'

/** The affiliations offered on registration/onboarding, in display order. */
export const SELECTABLE_AFFILIATIONS: SelectableAffiliation[] = [
  'NORSU_FACULTY_STAFF',
  'EXTERNAL_ORGANIZATION',
]

/** Selectable affiliations that belong to a managed campus organization. */
export const INTERNAL_AFFILIATIONS: SelectableAffiliation[] = ['NORSU_FACULTY_STAFF']

/** Organization types for external organizations (distinct from
 *  `OrganizationType`, which is the reservation requester snapshot). */
export type ExternalOrganizationType =
  | 'GOVERNMENT_AGENCY'
  | 'NGO'
  | 'PRIVATE_ORGANIZATION'
  | 'COMMUNITY_ORGANIZATION'
  | 'SCHOOL_UNIVERSITY'
  | 'OTHER'

export type VerificationStatus = 'PENDING' | 'APPROVED' | 'REJECTED' | 'SUSPENDED'

/** An external organization. Never an authentication mechanism. */
export interface Organization {
  id: number
  organization_code: string
  organization_name: string
  /** Acronym for managed INTERNAL organizations (CAS, CTED, …). */
  acronym?: string
  /** "CAS — College of Arts and Sciences"; the name alone when there is no acronym. */
  display_name?: string
  organization_type: ExternalOrganizationType
  organization_type_label: string
  /** True for the seeded campus organizations (never external). */
  is_internal?: boolean
  is_active?: boolean
  status_label?: string
  verification_status: VerificationStatus
  verification_status_label: string
  contact_person?: string
  contact_email?: string
  contact_number?: string
  member_count?: number
  /** Number of reservations linked to this registry record. */
  total_reservations?: number
  /** Date of the most recent linked reservation (YYYY-MM-DD). */
  last_reservation_date?: string | null
  created_by_name?: string
  created_at?: string
  // Detail-only fields.
  address?: string
  purpose?: string
  review_notes?: string
  reviewed_by_name?: string
  reviewed_at?: string | null
  updated_at?: string
  members?: OrganizationMember[]
  reservation_history?: OrganizationReservationHistoryRow[]
}

/** Identity-only external organization returned by the public search endpoint. */
export interface PublicOrganizationOption {
  id: number
  organization_code: string
  organization_name: string
  organization_type: ExternalOrganizationType
  organization_type_label: string
}

export interface OrganizationReservationHistoryRow {
  id: number
  reservation_id: string
  event_name: string
  date: string
  status: string
  status_label: string
  facility: string
}

export interface OrganizationDuplicateGroup {
  normalized_name: string
  organizations: Organization[]
}

/** Saved details released only after a returning-booker OTP verification. */
export interface BookerLookupDetails {
  organization_id: number | null
  organization_name: string
  organization_type: string
  contact_person: string
  contact_email: string
  contact_phone: string
  reservation_summary?: {
    total: number
    pending: number
    approved: number
    completed: number
    rejected: number
  }
  recent_reservations?: Array<{
    id: number
    reservation_id: string
    event_name: string
    purpose: string
    date: string
    created_at: string
    status: ReservationStatus
    facility__name: string
  }>
  pending_reservations?: Array<{
    id: number
    reservation_id: string
    event_name: string
    date: string
    created_at: string
    status: ReservationStatus
    facility__name: string
  }>
}

/**
 * A managed campus (INTERNAL) organization — CAS, CTED, CRIM, …
 *
 * Returned by /api/auth/internal-organizations/ for the registration and
 * affiliation pickers. The backend derives the requester type from these
 * records, so the client only ever submits the id.
 */
export interface InternalOrganization {
  id: number
  organization_code: string
  acronym: string
  organization_name: string
  display_name: string
  organization_type: 'INTERNAL'
  organization_type_label: string
  is_internal: true
  is_active: boolean
  verification_status: VerificationStatus
  verification_status_label: string
  status_label: string
}

export interface OrganizationMember {
  id: number
  username: string
  display_name: string
  email: string
  role: Role
  affiliation: string
  affiliation_label: string
  is_active: boolean
  date_joined: string
}

/** The affiliation block returned by /api/auth/affiliation/. */
export interface MyAffiliation {
  affiliation: Affiliation | ''
  affiliation_label: string
  has_affiliation: boolean
  organization_text: string
  organization: Organization | null
  organization_verification_status: VerificationStatus | ''
  can_create_reservations: boolean
  reservation_block_reason: string
}

export interface User {
  id: number
  username: string
  first_name: string
  last_name: string
  email: string
  role: Role
  organization: string
  display_name: string
  affiliation: Affiliation | ''
  affiliation_label: string
  organization_ref: Organization | null
  organization_verification_status: VerificationStatus | ''
  /** False only for accounts that have never completed the affiliation step. */
  has_affiliation: boolean
  can_create_reservations: boolean
  reservation_block_reason: string
  /**
   * Account approval (view-only policy). `is_approved` is the authoritative
   * server-side condition (the existing `is_active` flag); `is_view_only` is
   * its inverse and drives the pending-approval notice and hidden actions.
   * Distinct from `organization_verification_status`.
   */
  is_approved: boolean
  is_view_only: boolean
}

export interface ApprovalLetterSettings {
  authorized_signatory_name: string
  credentials: string
  designation: string
  approval_label: string
  sas_staff_display_name: string
  sas_staff_designation: string
  letter_title: string
  approval_message: string
  introductory_paragraphs: string
  instructions_template: string
  additional_content: string
  footer_disclaimer: string
  body_content: ApprovalLetterDocument
  version?: number
}

export interface ApprovalLetterDocumentNode {
  type: string
  attrs?: Record<string, string | number | null>
  content?: ApprovalLetterDocumentNode[]
  text?: string
  marks?: Array<{ type: 'bold' | 'italic' }>
}

export interface ApprovalLetterDocument {
  type: 'doc'
  content: ApprovalLetterDocumentNode[]
}

export interface ApprovalLetterTemplateVersionPage {
  results: ApprovalLetterTemplateVersion[]
  count: number
  page: number
  page_size: number
  pages: number
}

export interface ApprovalLetterTemplateVersion {
  id: number
  version: number
  configuration: ApprovalLetterSettings
  modified_by_name: string
  change_note: string
  created_at: string
}

export type FacilityStatus = 'OPERATIONAL' | 'MAINTENANCE'
export type FacilityType =
  | 'GYMNASIUM'
  | 'CAFETERIA'
  | 'AVR'
  | 'MULTI_PURPOSE'
  | 'OUTDOOR'
  | 'OTHER'

export interface OperatingHour {
  id: number
  day_of_week: number
  day_label: string
  open_time: string | null
  close_time: string | null
  is_closed: boolean
}

export interface FacilityAvailability {
  status: FacilityStatus
  is_operational: boolean
  date?: string
  overlapping_reservations?: number
  available?: boolean
}

/** One image in a facility's gallery (primary first). */
export interface FacilityImage {
  /** Null for a legacy single image that has no gallery row yet. */
  id: number | null
  url: string
  is_primary: boolean
  order: number
}

/** How a facility is physically seated (null means not verified yet). */
export type SeatingType = 'tables_and_chairs' | 'fixed_rows' | 'open_floor'

export interface Facility {
  id: number
  name: string
  facility_type: FacilityType
  facility_type_label: string
  description: string
  capacity: number
  location: string
  image: string | null
  rules: string[]
  /** Drives the wizard's resource suggestions; null when unverified. */
  seating_type: SeatingType | null
  seating_type_label: string
  /** Seats the facility already provides at its own tables/fixed rows. */
  built_in_seats: number | null
  /** Tokens such as `tables`, `chairs`, `projector`, `sound_system`, `stage`. */
  built_ins: string[]
  /**
   * Declared built-in tokens backed by an active facility resource.
   *
   * Derived server-side; absent on old cached payloads — never assume.
   */
  built_in_amenities?: string[]
  status: FacilityStatus
  status_label: string
  is_active: boolean
  /** The gallery, primary first. Absent on old cached payloads — never assume. */
  images?: FacilityImage[]
  /** True when the facility has reservations and must be archived, not deleted. */
  has_history: boolean
  reservation_count: number
  availability: FacilityAvailability
  operating_hours?: OperatingHour[]
}

/**
 * Writable payload for administering a facility.
 *
 * The admin form sends a `FormData` (to carry the image), so this mostly
 * exists to document the shape and for JSON callers such as "restore".
 */
export interface FacilityPayload {
  name: string
  facility_type: FacilityType
  description: string
  capacity: number
  location: string
  status: FacilityStatus
  is_active: boolean
  seating_type?: SeatingType | null
  built_in_seats?: number | null
  built_ins?: string[]
  /** Built-in amenity tokens that are backed by an active facility resource.
   *
   * This mirrors the backend's configured-built-in interpretation: a token is
   * only treated as an effective built-in amenity when the facility has an
   * active resource row whose equipment name matches the token. Items without
   * that backing are still stored on the facility, but they are not effective
   * built-in amenities for reservation purposes.
   */
  built_in_amenities?: string[]
  image?: File | null
}

/** Reservability level computed from the schedule + item status. */
export type AvailabilityLevel = 'AVAILABLE' | 'PARTIAL' | 'UNAVAILABLE'

/** Item-level operational status (set by GSU staff, not schedule-derived). */
export type EquipmentStatus = 'AVAILABLE' | 'MAINTENANCE' | 'UNAVAILABLE' | 'RETIRED'

export type EquipmentCondition = 'EXCELLENT' | 'GOOD' | 'FAIR' | 'POOR' | 'DAMAGED'

/** How an equipment item is priced on a reservation. */
export type EquipmentPricingMethod = 'PER_UNIT' | 'DURATION' | 'PACKAGE'

export interface EquipmentAvailability {
  total: number
  /** Units free during the selected window (or at-a-glance). */
  available: number
  /** Not included in the unauthenticated catalog response. */
  reserved?: number
  /** Not included in the unauthenticated catalog response. */
  under_maintenance?: number
  status: string
}

export interface ReservationBreakdownItem {
  reservation_id: string
  organization_name: string
  event_name: string
  date: string
  start_time: string
  end_time: string
  quantity: number
  status: string
  status_label: string
}

export interface EquipmentCategory {
  id: number
  name: string
  icon: string
  description: string
}

/**
 * One image in an equipment item's gallery.
 *
 * `id` is null for a legacy single image that has no gallery row yet (the
 * backend synthesizes that entry): such an image is display-only and cannot be
 * reordered, made primary, or deleted through the gallery endpoints.
 */
export interface EquipmentImage {
  id: number | null
  url: string
  caption: string
  display_order: number
  is_primary: boolean
}

export interface Equipment {
  id: number
  name: string
  category: EquipmentCategory
  description: string
  total_quantity: number
  unit: string
  /** Per-unit price configured by the GSU Office ("1000.00"). "0.00" = free / no item override. */
  price: string
  /** Authoritative pricing method used by the backend reservation quote. */
  pricing_method: EquipmentPricingMethod
  pricing_method_label: string
  /** Configured per-unit rate (PER_UNIT pricing). "0.00" = not configured. */
  unit_price: string
  /** Configured half-day rate (DURATION pricing, 4–7.99 scheduled hours). */
  half_day_price: string
  /** Configured whole-day rate (DURATION pricing, 8+ scheduled hours). */
  whole_day_price: string
  /** Configured hourly rate (DURATION pricing, under 4 scheduled hours). */
  hourly_rate: string
  /** Configured package price (PACKAGE pricing). "0.00" = use category rate. */
  package_price: string
  /**
   * Flat operator/service fee charged once per reservation on weekends or when
   * a weekday booking ends after 5:00 PM. "0.00" = no operator fee.
   */
  operator_fee?: string
  condition: EquipmentCondition
  condition_label: string
  status: EquipmentStatus
  status_label: string
  storage_location: string
  asset_code: string
  /** Legacy single image. Prefer `images`; kept for backward compatibility. */
  image: string | null
  /** The gallery, primary first. Absent on old cached payloads — never assume. */
  images?: EquipmentImage[]
  notes: string
  is_active: boolean
  /** True when the item must be archived rather than hard-deleted on removal. */
  has_history: boolean
  availability: EquipmentAvailability
  reservation_breakdown?: ReservationBreakdownItem[]
  open_maintenance?: number
  /**
   * The current user's own OPEN maintenance report for this item, or null.
   * Present on the detail endpoint only. When set, the detail page offers
   * "Edit my report" instead of a second "Report an issue" submission.
   */
  my_open_report?: MaintenanceRecord | null
  created_at: string
  updated_at: string
}

/**
 * The minimal shape the reservation form needs from a resource. Both the
 * global `Equipment` item and a facility-scoped `FacilityResource` satisfy it,
 * so the wizard can render either without special-casing.
 */
export interface ReservableResource {
  id: number
  name: string
  category: EquipmentCategory
  description: string
  total_quantity: number
  unit: string
  status: string
  status_label: string
  /** Facility installation behavior; absent on the global equipment shape. */
  allocation_type?: FacilityResourceAllocationType
  /** Optional location shown in the image lightbox (Equipment only). */
  storage_location?: string
  image: string | null
  images?: EquipmentImage[]
  availability: EquipmentAvailability
}

/** Facility-side availability status set by staff. */
export type FacilityResourceStatus = 'AVAILABLE' | 'UNAVAILABLE' | 'MAINTENANCE' | 'DAMAGED'
export type FacilityResourceAllocationType = 'RESERVABLE' | 'FIXED'

/**
 * One resource/equipment item assigned to a specific facility.
 *
 * `equipment_id` is the equipment identity (what a reservation references);
 * `id` is the assignment row itself. `availability` is window-aware and capped
 * by the facility's own assigned quantity.
 */
export interface FacilityResource {
  id: number
  facility: number
  equipment_id: number
  name: string
  equipment_description: string
  category: EquipmentCategory
  unit: string
  condition: EquipmentCondition
  condition_label: string
  equipment_status: EquipmentStatus
  allocation_type: FacilityResourceAllocationType
  status: FacilityResourceStatus
  status_label: string
  /** Units assigned to this facility (0 inherits the global inventory). */
  quantity: number
  total_quantity: number
  description: string
  notes: string
  additional_fee: string
  /** Whether the requester may opt in to the operator/service. */
  operator_available: boolean
  /** When true the operator fee is always charged for this resource. */
  operator_required: boolean
  operator_fee: string
  display_order: number
  /** False when staff deactivate the assignment (hidden from the form). */
  is_active: boolean
  availability: EquipmentAvailability
  image: string | null
  images: EquipmentImage[]
}


/**
 * Writable payload for configuring which equipment belongs to a facility.
 *
 * Only the fields an administrator manages live here; the read shape
 * (`FacilityResource`) carries derived availability and display data.
 */
export interface FacilityResourcePayload {
  facility: number
  equipment: number
  allocation_type?: FacilityResourceAllocationType
  /** Units at this facility; 0 inherits the equipment's total inventory. */
  quantity?: number
  status?: FacilityResourceStatus
  additional_fee?: string
  operator_available?: boolean
  operator_required?: boolean
  operator_fee?: string
  description?: string
  notes?: string
  display_order?: number
  is_active?: boolean
}

export interface EquipmentStats {
  equipment_types: number
  total_units: number
  available_units: number
  /** Internal operational totals are returned to staff only. */
  reserved_units?: number
  under_maintenance_units?: number
  unavailable_units?: number
  damaged_records?: number
}

export interface EquipmentHistoryItem {
  reservation: number
  reservation_id: string
  /** Organization behind the reservation ("" when none could be resolved). */
  organization_name: string
  event_name: string
  date: string
  quantity: number
  status: ReservationStatus
  status_label: string
}

export type ReservationStatus =
  | 'PENDING'
  | 'APPROVED'
  | 'ACTIVE'
  | 'COMPLETED'
  | 'REJECTED'
  | 'CANCELLED'
  /** Marked by an administrator after an approved event ended unattended. */
  | 'NO_SHOW'
  /** Reached its event start time without being approved. */
  | 'EXPIRED'

/** Who the reservation is FOR — independent of who created it. */
export type RequesterType = 'CAMPUS' | 'EXTERNAL'

export type OrganizationType =
  | 'SCHOOL'
  | 'GOVERNMENT'
  | 'PRIVATE'
  | 'NGO'
  | 'COMMUNITY'
  | 'SPORTS'
  | 'COMPANY'
  | 'INDIVIDUAL'
  | 'OTHER'

export type EventType =
  | 'SEMINAR'
  | 'MEETING'
  | 'WORKSHOP'
  | 'TRAINING'
  | 'SPORTS'
  | 'CONFERENCE'
  | 'RECOGNITION'
  | 'ORIENTATION'
  | 'CULTURAL'
  | 'ACADEMIC'
  | 'OTHER'

export interface ReservationItem {
  id: number
  equipment: number
  equipment_id: number
  equipment_name: string
  category: string
  condition: string
  quantity: number
  /** Opt-in state for the resource operator/service (null = legacy auto). */
  operator_requested: boolean | null
  returned: boolean
}

/** One snapshotted priced line item on a reservation (external org only). */
export interface ReservationFee {
  id: number
  fee_type: 'FACILITY' | 'OVERTIME' | 'EQUIPMENT' | 'OPERATOR' | 'EXTENDED_HOURS'
  fee_type_label: string
  description: string
  /** Formatted quantity, e.g. "100" or "4" (hours). */
  quantity: string
  /** "flat" | "unit" | "hour" — how the line is charged. */
  unit: string
  unit_price: string
  subtotal: string
  created_at: string
}

/**
 * A quote line from the pricing engine. Money is a fixed-point string so no
 * rate is ever rounded or invented by the client — the backend is the source
 * of truth for every amount.
 */
export interface PricingFeeLine {
  fee_type: 'FACILITY' | 'OVERTIME' | 'EQUIPMENT' | 'OPERATOR' | 'ENVIRONMENTAL' | 'EXTENDED_HOURS'
  fee_type_label: string
  description: string
  quantity: string
  unit: string
  unit_price: string
  subtotal: string
  equipment_id?: number | null
  equipment_category_id?: number | null
  /** The selected item's configured counting unit (EQUIPMENT lines only). */
  equipment_unit?: string | null
  waived?: boolean
  waiver_reason?: string
  rental_period?: 'WHOLE_DAY' | 'HALF_DAY' | 'PER_HOUR' | ''
  period_label?: string
}

/**
 * An estimated external-organization cost breakdown. Internal requesters always
 * receive `external: false` with an empty `fees` list and a ₱0.00 total, so the
 * external rates are never presented as if they were being charged.
 */
export interface PricingQuote {
  requester_type: RequesterType
  requester_type_label: string
  external: boolean
  currency: string
  facility_id: number | null
  /** Scheduled duration in hours (from start_time → end_time), e.g. "4". */
  duration_hours: string
  /** Hours covered by the flat facility fee (e.g. 9 for the standard day). */
  included_hours: string
  /** Hours beyond the included base period, billed as overtime (e.g. "2"). */
  overtime_hours: string
  /** Backend-computed sum of the EQUIPMENT fee lines (e.g. "3260.00"). */
  equipment_subtotal: string
  fees: PricingFeeLine[]
  total: string
  reference_total: string
  /** Human note clarifying that the amount is an estimate until approval. */
  note: string
}

export interface ReservationEvent {
  id: number
  event_type:
    | 'CREATED'
    | 'SUBMITTED'
    | 'APPROVED'
    | 'REJECTED'
    | 'CHANGES_REQUESTED'
    | 'UPDATED'
    | 'CANCELLED'
    | 'CHECKED_IN'
    | 'CHECKED_OUT'
    | 'NO_SHOW'
    | 'REMINDER_SENT'
    | 'COMMENT'
    | 'EXPIRED'
    | 'REBOOKED'
    | 'PAYMENT_RECORDED'
    | 'NEW_SCHEDULE_REQUESTED'
  event_type_label: string
  actor: number | null
  actor_name: string
  /** Recipient of an email recorded by this event (e.g. a revision request). */
  recipient_email?: string
  from_status: string
  to_status: string
  message: string
  created_at: string
}

export interface InspectionReport {
  id: number
  facility_condition: 'EXCELLENT' | 'GOOD' | 'FAIR' | 'POOR' | 'DAMAGED'
  facility_condition_label: string
  equipment_returned: boolean
  missing_items: string
  notes: string
  photo: string | null
  reported_by_name: string
  created_at: string
}

export interface ReservationPaymentInfo {
  payment_type: 'DOWN_PAYMENT' | 'FULL_PAYMENT'
  payment_type_label: string
  /** Snapshotted total reservation price from the existing fee calculation. */
  total_amount: string
  /** Automatic 50% down payment for the current total. */
  down_payment_amount: string
  /** Required amount for the selected payment type (50% or 100%). */
  required_amount: string
  amount_paid: string
  remaining_balance: string
  status: 'UNPAID' | 'PARTIALLY_PAID' | 'FULLY_PAID'
  status_label: string
  is_configured: boolean
  is_outstanding: boolean
  /** Message the admin must acknowledge before approving, when outstanding. */
  approval_warning: string | null
}

export interface ReservationSummary {
  id: number
  reservation_id: string
  event_name: string
  event_type: EventType
  event_type_label: string
  requester_type: RequesterType
  requester_type_label: string
  organization: string
  affiliation: string
  affiliation_label: string
  organization_code: string
  organization_type: string
  organization_type_label: string
  expected_participants: number
  contact_person: string
  contact_email: string
  /** Address notifications for this reservation are actually sent to. */
  requester_email: string
  /** Contact mobile number, or null for reservations created before the field existed. */
  contact_phone: string | null
  created_by_name: string
  special_requirements: string
  facility: string
  facility_id: number
  facility_type: FacilityType
  requester: string
  requester_id: number | null
  date: string
  start_time: string
  end_time: string
  status: ReservationStatus
  status_label: string
  /** Human explanation for the current status (populated when expired). */
  status_reason: string
  /** Id of the expired reservation this one was created from (rebook). */
  rebooked_from: number | null
  /** Reservation code of `rebooked_from`, or '' when this is not a rebook. */
  rebooked_from_reference: string
  /** ISO datetime when the 3-hour check-in window opens (start − 3h). */
  check_in_open_time: string
  /** Server-computed: has the 3-hour check-in window opened yet? */
  check_in_window_open: boolean
  /** Server-computed: may the current user cancel this reservation under the existing policy? */
  can_cancel: boolean
  /** Server-computed reason when cancellation is blocked; null when allowed. */
  cancellation_reason: string | null
  /**
   * Server-computed: may the current user edit and resubmit this reservation?
   * (Owner or GSU staff, and the reservation is still awaiting review — the
   * same rule the resubmit endpoint enforces.)
   */
  can_edit: boolean
  /**
   * Server-computed (staff only): may the current user mark this reservation
   * as a no-show? True only for an APPROVED, never checked-in reservation
   * whose calendar date is at least one day in the past (i.e. from the day
   * after the event onward — not 24 hours after its start time).
   */
  can_mark_no_show: boolean
  /**
   * Server-computed: an administrator has requested changes and the
   * reservation is still awaiting review — the requester is expected to edit.
   */
  changes_requested: boolean
  checked_in_at: string | null
  checked_out_at: string | null
  resources: string[]
  /** Snapshotted external-organization total. Always "0.00" for campus users. */
  estimated_total: string
  /** Priced fee breakdown (external org only); empty for campus users. */
  fees: ReservationFee[]
  /** Staff-only payment tracking for external reservations. */
  payment?: ReservationPaymentInfo | null
  /** Staff-only diagnostic: delivery state of the approval email. */
  approval_email_status: string
  approval_email_status_label: string
  generated_approval_status: 'NOT_STARTED' | 'GENERATED' | 'FAILED'
  generated_approval_status_label: string
  generated_approval_error: string
  /** When the current approval letter PDF was last generated successfully. */
  generated_approval_at: string | null
  /** Staff-only: can the GSU sound-system routing letter be opened? */
  gso_routing_letter_available: boolean
  /** Staff-only: when the current GSU routing letter PDF was generated. */
  gso_routing_letter_generated_at: string | null
  /** Staff-only: can the CAS LED-wall routing letter be opened? */
  cas_routing_letter_available: boolean
  /** Staff-only: when the current CAS routing letter PDF was generated. */
  cas_routing_letter_generated_at: string | null
  approval_pdf_available: boolean
  approval_docx_available: boolean
  approval_email_sent_at: string | null
  approval_email_attempts: number
  approval_email_last_error: string
  approval_document_status: 'NOT_REQUIRED' | 'AWAITING' | 'SUBMITTED'
  approval_document_status_label: string
  created_at: string
}

export interface AvailabilityItem {
  equipment_id: number
  name: string | null
  category: string | null
  /** Quantity the user asked for. */
  requested: number
  /** Units free during the selected date/time window (total − reserved − maintenance). */
  available: number
  /** Total inventory of the item. */
  total: number
  status: 'AVAILABLE' | 'PARTIAL' | 'UNAVAILABLE'
  message: string
}

export interface FacilityConflict {
  reservation_id: string
  event_name: string
  start_time: string
  end_time: string
  status: ReservationStatus
  requester: string
}

export interface AvailabilityCheck {
  facility: {
    id: number
    name: string
    status: FacilityStatus
    available: boolean
    operating_hours: {
      open: string | null
      close: string | null
      within_hours: boolean
    } | null
    conflicts: FacilityConflict[]
  }
  items: AvailabilityItem[]
  problems: { type: string; message: string }[]
  overall: { ok: boolean; message: string }
  requested: { date: string; start_time: string; end_time: string }
  /** Estimated external-organization cost for the requested items/schedule. */
  pricing?: PricingQuote
  alternatives?: AlternativeSlot[]
}

export interface AlternativeSlot {
  date: string
  start_time: string
  end_time: string
  duration: string
  /** Cost estimate for this alternative — recalculated per slot, never stale. */
  pricing?: PricingQuote
}

export interface Recommendation {
  equipment_id: number
  name: string
  category: string
  quantity: number // rule-based recommendation (uncapped by inventory)
  available: number // units available during the proposed schedule
  recommended: number // min(quantity, available) — safe prefill
  status: 'AVAILABLE' | 'PARTIAL' | 'UNAVAILABLE'
  can_fulfill: boolean // true when available >= quantity
  reason: string // why this quantity, e.g. "1 chair per participant"
  calculation: string // exact arithmetic, e.g. "ceil(29 / 10) = 3"
  warning: string | null // only when the rule quantity exceeds stock
  /** Official configured rate for this item, or null when unpriced. */
  unit_price?: string | null
  /** Payable estimate for the requester type (zero for internal reservations). */
  estimated_cost?: string
  /** Official reference value for the recommended quantity. */
  reference_cost?: string
  /** True when this item is chargeable for the requester type. */
  fee_applies?: boolean
}

export interface ReservationDetail extends ReservationSummary {
  description: string
  purpose: string
  organization_address?: string
  representative_position?: string
  notes: string
  rejection_reason: string
  checkin_code: string
  early_check_in_override: boolean
  approved_by_name: string
  approved_at: string | null
  /** Administrator who explicitly marked the reservation as a no-show. */
  no_show_marked_by_name: string
  /** When the no-show was recorded (null unless status is NO_SHOW). */
  no_show_marked_at: string | null
  /** When the automatic three-days-before reminder was delivered. */
  reminder_sent_at: string | null
  items: ReservationItem[]
  events: ReservationEvent[]
  inspection: InspectionReport | null
  /** The reservation a rebook / new-schedule request created, if any. */
  rescheduled_to: {
    id: number
    reservation_id: string
    status: ReservationStatus
    status_label: string
  } | null
  availability: {
    ok: boolean
    facility: AvailabilityCheck['facility']
    items: AvailabilityItem[]
    problems: { type: string; message: string }[]
  }
  /** Staff-only: latest reschedule request on this reservation. */
  reschedule_request?: {
    id: number
    reservation_reference: string
    current_date: string
    current_start_time: string
    current_end_time: string
    requested_date: string
    requested_start_time: string
    requested_end_time: string
    reason: string
    status: 'PENDING' | 'APPROVED' | 'REJECTED' | 'INFO_REQUIRED'
    status_label: string
    admin_message: string
    rejection_reason: string
    submitted_at: string
    reviewed_by_name: string
    reviewed_at: string | null
  } | null
}

export interface CalendarEvent {
  id: number
  reservation_id: string
  title: string
  start: string // 2026-09-14T09:00
  end: string
  facility_id: number
  facility: string
  status: ReservationStatus
  requester: string
  is_sas_staff: boolean
  requester_type?: string
  organization?: string
  contact_person?: string
  contact_email?: string
  created_by?: string
}

/** Privacy-limited event data returned to the reservation date picker. */
export interface BookedDateEvent {
  event_name: string
  facility_name: string
  date: string
  start_time: string
  end_time: string
  status: ReservationStatus
  status_label: string
  /** Requested resource names — public-safe, no quantities or contact data. */
  resources?: string[]
}

export interface Paginated<T> {
  count: number
  next: string | null
  previous: string | null
  results: T[]
}

export type NotificationType = 'RESERVATION' | 'EQUIPMENT' | 'MAINTENANCE' | 'SYSTEM'

export interface Notification {
  id: number
  /** `possible_no_show` rows are backed by the active alert record. */
  source?: 'notification' | 'possible_no_show'
  type: NotificationType
  type_label: string
  title: string
  message: string
  link: string
  read: boolean
  created_at: string
  time_ago: string
  stage?: NoShowAlertStage
  stage_label?: string
  reference?: string
  event_name?: string
  facility?: string
  requester?: string
  date?: string
  start_time?: string
  time_label?: string
  no_check_in_label?: string
}

export interface PushDevice {
  id: number
  device_name: string
  endpoint_fingerprint: string
  active: boolean
  created_at: string
  updated_at: string
  last_successful_delivery: string | null
}

export interface PushSubscriptionPayload {
  device_name: string
  endpoint: string
  keys: { p256dh: string; auth: string }
}

/**
 * Administrator warning for an APPROVED reservation with no recorded check-in.
 *
 * Stage, minutes and labels are computed by the backend; the UI never derives
 * its own policy from the clock. `acknowledged` is the staff "read" state.
 */
export type NoShowAlertStage = 'UPCOMING' | 'START_REACHED' | 'NO_SHOW_RISK'

export interface NoShowAlert {
  id: number
  /** Database id of the reservation (used for the detail link). */
  reservation: number
  reference: string
  event_name: string
  facility: string
  facility_id: number
  requester: string
  requester_id: number | null
  date: string
  start_time: string
  end_time: string
  status: ReservationStatus
  status_label: string
  stage: NoShowAlertStage
  stage_label: string
  acknowledged: boolean
  acknowledged_at: string | null
  detected_at: string
  stage_changed_at: string
  updated_at: string
  link: string
  minutes_until_start: number | null
  minutes_since_start: number | null
  time_label: string
  no_check_in_label: string
}

/**
 * An overdue reservation that still needs an explicit no-show decision.
 *
 * The backend lists it (scheduled end time passed, no check-in, never
 * cancelled/completed/NO_SHOW) but never changes its status. `can_mark_no_show`
 * is the existing workflow rule, so the UI can say when the administrator
 * action becomes available without duplicating that policy.
 */
export interface AwaitingNoShowReview {
  /** Database id of the reservation (used for the detail link). */
  reservation: number
  reference: string
  event_name: string
  facility: string
  facility_id: number
  requester: string
  requester_id: number | null
  date: string
  start_time: string
  end_time: string
  status: ReservationStatus
  status_label: string
  link: string
  /** "Ended 2 hours ago" — computed by the backend clock. */
  time_label: string
  minutes_since_end: number
  no_check_in_label: string
  can_mark_no_show: boolean
}

/** Dashboard no-show payload: two groups that are never merged. */
export interface NoShowAlertsResponse {
  count: number
  unread: number
  results: NoShowAlert[]
  review_count: number
  awaiting_review: AwaitingNoShowReview[]
}

/** Compact reservation row for server-computed dashboard lists. */
export interface DashboardReservationRow {
  id: number
  reservation_id: string
  event_name: string
  facility: string
  facility_id: number
  requester: string
  date: string
  start_time: string
  end_time: string
  status: ReservationStatus
  status_label: string
}

export interface EquipmentAttentionRow {
  id: number
  name: string
  category: string
  condition: EquipmentCondition
  condition_label: string
  available: number
  total_quantity: number
  availability_status: 'AVAILABLE' | 'UNAVAILABLE'
}

export interface DashboardSummary {
  total_reservations: number
  pending_requests: number
  active_today: number
  facilities: number
  equipment_types: number
  equipment: number
  campus_reservations: number
  external_reservations: number
  facility_utilization: number
  cancellation_rate: number
  no_show_rate: number
  /** The backend's local date (Asia/Manila) that "today" was computed with. */
  today_date: string
  /** Server-computed in Asia/Manila time (not the browser's clock). */
  today: DashboardReservationRow[]
  upcoming: DashboardReservationRow[]
  pending: DashboardReservationRow[]
  recent: DashboardReservationRow[]
  equipment_attention: EquipmentAttentionRow[]
}

export interface RequesterBreakdown {
  days: number
  campus: number
  external: number
  external_facility_usage: { facility: string; count: number }[]
}

/** Compact campus-user profile for the admin "reserve on behalf of" picker. */
export interface CampusUserOption {
  id: number
  display_name: string
  username: string
  email: string
  organization: string
  role: Role
}

// ---------------------------------------------------------------------------
// Administrator user management + login activity
// ---------------------------------------------------------------------------

/** One registered account, as listed in the administrator user table. */
export interface AdminUser {
  id: number
  username: string
  first_name: string
  last_name: string
  display_name: string
  email: string
  role: Role
  role_label: string
  affiliation: Affiliation | ''
  affiliation_label: string
  organization_ref: Organization | null
  is_active: boolean
  /** Account approval (the existing is_active flag) — drives view-only mode. */
  is_approved: boolean
  is_staff: boolean
  is_superuser: boolean
  date_joined: string
  last_login: string | null
  /** True when the backend refuses deletion (superuser or the current admin). */
  is_protected: boolean
}

/** Editable payload for administrator account creation. */
export interface AdminUserCreatePayload {
  username: string
  email: string
  first_name: string
  last_name: string
  role: Role
  /** Omit to have the backend generate a one-time temporary password. */
  password?: string
}

/** Editable profile/role fields for an existing account. */
export interface AdminUserUpdatePayload {
  username: string
  email: string
  first_name: string
  last_name: string
  role: Role
}

/**
 * A newly created account. `temporary_password` is present only when the
 * administrator did not supply one; it is returned exactly once and is never
 * available from the list/detail endpoints.
 */
export interface AdminUserCreateResult extends AdminUser {
  temporary_password?: string | null
}

/**
 * Result of an administrator deactivating or reactivating an account.
 * `user` is the updated row, so the caller never has to guess the new status.
 */
export interface AdminUserStatusResult {
  detail: string
  user: AdminUser
}

/** Result of a password reset; a generated password is shown exactly once. */
export interface AdminUserPasswordResult {
  detail: string
  temporary_password: string | null
}

/** How an account authenticated. */
export type LoginMethod = 'PASSWORD' | 'GOOGLE'

/** Outcome of the recorded sign-in (only successes are stored). */
export type LoginStatus = 'SUCCESS' | 'FAILED'

/** One login event in the administrator login-activity table. */
export interface LoginActivity {
  id: number
  /** Null once the account has been deleted; identity fields are snapshotted. */
  user: number | null
  user_name: string
  email: string
  role: Role | ''
  role_label: string
  method: LoginMethod
  method_label: string
  status: LoginStatus
  status_label: string
  ip_address: string | null
  created_at: string
}

export interface TrendPoint {
  month: string
  label: string
  total: number
}

export interface FacilityUtilization {
  overall: number
  days: number
  facilities: {
    facility_id: number
    name: string
    capacity_hours: number
    booked_hours: number
    utilization: number
  }[]
}

export interface EquipmentUtilization {
  overall: number
  items: {
    equipment_id: number
    name: string
    category: string
    total: number
    reserved: number
    utilization: number
  }[]
}

export interface Utilization {
  facility: FacilityUtilization
  equipment: EquipmentUtilization
}

export interface Insights {
  cancellation_rate: number
  no_show_rate: number
  peak_periods: { hour: number; count: number }[]
  most_requested: {
    facilities: { facility__name: string; count: number }[]
    equipment: { equipment__name: string; quantity: number }[]
  }
}

export interface ReportDefinition {
  slug: string
  title: string
  description: string
}

export interface ReportDetail extends ReportDefinition {
  preview: { headers: string[]; rows: (string | number)[][]; count: number }
  range: { from: string | null; to: string | null }
}

export interface MaintenanceRecord {
  id: number
  equipment: number
  equipment_name: string
  quantity: number
  issue_type: 'DAMAGE' | 'MISSING' | 'MALFUNCTION' | 'MAINTENANCE'
  issue_type_label: string
  description: string
  photo: string | null
  reported_by: number
  reported_by_name: string
  status: 'OPEN' | 'RESOLVED'
  status_label: string
  created_at: string
  resolved_at: string | null
}
