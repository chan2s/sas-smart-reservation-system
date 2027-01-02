import { useEffect, useMemo, useRef, useState } from 'react'
import { useQueryClient } from '@tanstack/react-query'
import { Link, useNavigate, useParams, useSearchParams } from 'react-router-dom'
import {
  AlertTriangle,
  ArrowLeft,
  ArrowRight,
  Building2,
  CheckCircle2,
  MessageSquareWarning,
  Search,
  WifiOff,
} from 'lucide-react'
import { format } from 'date-fns'
import {
  useAvailabilityCheck,
  useCreateReservation,
  useFacilities,
  useFacilityResources,
  useInternalOrganizations,
  useOrganizations,
  usePublicOrganizations,
  useReservations,
} from '@/hooks/queries'
import { useSuggestedResources } from '@/hooks/useSuggestedResources'
import { useToast } from '@/components/ui/Toast'
import { ApiError, api, endpoints } from '@/lib/api'
import { Button } from '@/components/ui/Button'
import { Card, CardHeader } from '@/components/ui/Card'
import { Field, Input, Select } from '@/components/ui/Form'
import { Badge } from '@/components/ui/Badge'
import { Stepper } from '@/components/reservations/Stepper'
import { DetailsStep } from '@/components/reservations/DetailsStep'
import { ReservationOverview } from '@/components/reservations/ReservationOverview'
import type { OperatorConfig } from '@/components/reservations/OtherEquipmentPicker'
import {
  EARLIEST_START_TIME,
  StepFacility,
  StepSchedule,
  StepReview,
  ConfirmationRow,
  AVAILABILITY_STATUS_MESSAGE,
  type AvailabilityStatus,
} from '@/components/reservations/wizard-steps'
import {
  EMPTY_DETAILS,
  clearDraft,
  loadDraft,
  missingFieldLabels,
  newSubmissionKey,
  clampItemsToAvailability,
  publicRequesterValidationErrors,
  reservationFieldErrors,
  saveDraft,
  toCreateReservationPayload,
  toResubmitPayload,
  type ContactDraft,
  type EventDetailsDraft,
  type SubmitItems,
  type WizardDraft,
} from '@/lib/reservationDraft'
import { useAuth } from '@/hooks/useAuth'
import { useOffline } from '@/hooks/useOffline'
import { enqueueReservationCreate } from '@/lib/offline/operations'
import { OrganizationStatusNotice } from '@/components/organizations/OrganizationStatusNotice'
import { cn, formatDateTime, formatTime } from '@/lib/utils'
import { manilaCalendarDate } from '@/components/reservations/wizard-steps'
import type {
  AlternativeSlot,
  AvailabilityCheck as AvailabilityCheckResult,
  BookerLookupDetails,
  ReservationDetail,
  ReservableResource,
  ExternalOrganizationType,
  InternalOrganization,
  Organization,
} from '@/lib/types'
import type { PublicReservationSubmission } from '@/lib/api'

const reservationControlClass =
  '!h-11 !rounded-md !border-slate-300 !bg-white !text-slate-900 placeholder:!text-slate-400 hover:!border-slate-400 focus:!border-brand focus:!ring-4 focus:!ring-brand/10'
const reservationInvalidControlClass =
  '!border-status-rejected focus:!border-status-rejected focus:!ring-status-rejected/10'

/**
 * Shared reservation flow with organization-specific intake and requester steps.
 *
 * Details and Resources are ONE step: the event form sits above the suggested
 * resources, so nothing captured in a previous step is ever asked for again.
 * Facility / date / time reappear only as a read-only summary on Review.
 */
const CAMPUS_STEPS = [
  { key: 'facility', label: 'Facility' },
  { key: 'schedule', label: 'Schedule' },
  { key: 'details', label: 'Details & Resources' },
  { key: 'review', label: 'Review' },
]

const ADMIN_STEPS = [{ key: 'requester', label: 'Requester' }, ...CAMPUS_STEPS]
const PUBLIC_STEPS = [{ key: 'requester', label: 'Organization' }, ...CAMPUS_STEPS]

type StepKey = (typeof ADMIN_STEPS)[number]['key']

const EMPTY_EXTERNAL = {
  organization: '',
  organization_type: 'SCHOOL',
  contact_person: '',
  contact_email: '',
}

export function ReservationWizardPage() {
  const navigate = useNavigate()
  const { id: routeId } = useParams()
  const { organizationType } = useParams()
  const [searchParams] = useSearchParams()
  const publicEditReference = searchParams.get('publicEdit') ?? ''
  const publicFlow = organizationType === 'internal' || organizationType === 'external' || Boolean(publicEditReference)
  const wizardActionBarRef = useRef<HTMLDivElement>(null)
  const publicRequesterType = organizationType === 'external' ? 'EXTERNAL' : 'CAMPUS'
  const { toast } = useToast()
  const queryClient = useQueryClient()
  const { user, isStaff, loading: authLoading, updateUser } = useAuth()
  const isAdmin = !publicFlow && user?.role === 'ADMIN'

  // Keep the mobile action bar above the on-screen keyboard on browsers where
  // the layout viewport remains taller than the visible VisualViewport.
  useEffect(() => {
    const actionBar = wizardActionBarRef.current
    const viewport = window.visualViewport
    if (!actionBar || !viewport) return

    const updateKeyboardInset = () => {
      const activeElement = document.activeElement
      const editingText =
        activeElement instanceof HTMLElement &&
        (activeElement.matches('input, textarea, select') || activeElement.isContentEditable)
      const inset = editingText
        ? Math.max(0, window.innerHeight - viewport.offsetTop - viewport.height)
        : 0
      actionBar.style.setProperty('--wizard-keyboard-inset', `${Math.round(inset)}px`)
    }

    viewport.addEventListener('resize', updateKeyboardInset)
    viewport.addEventListener('scroll', updateKeyboardInset)
    document.addEventListener('focusin', updateKeyboardInset)
    document.addEventListener('focusout', updateKeyboardInset)
    updateKeyboardInset()

    return () => {
      viewport.removeEventListener('resize', updateKeyboardInset)
      viewport.removeEventListener('scroll', updateKeyboardInset)
      document.removeEventListener('focusin', updateKeyboardInset)
      document.removeEventListener('focusout', updateKeyboardInset)
    }
  }, [])

  // Organization approval can change while this SPA session remains open.
  // Refresh the server-authoritative profile on wizard entry so the banner and
  // client-side submit state reflect the current organization verification.
  useEffect(() => {
    let cancelled = false
    if (publicFlow) return
    api
      .me()
      .then((profile) => {
        if (!cancelled) updateUser(profile)
      })
      .catch(() => {
        // The reservation API remains authoritative; keep the current profile
        // if this best-effort display refresh is temporarily unavailable.
      })
    return () => {
      cancelled = true
    }
  }, [updateUser, publicFlow])

  // A refresh must not wipe the wizard: the draft is restored from
  // sessionStorage on mount and written back on every change below.
  // A `?facility=` link from a facility page wins over the draft — but only
  // its facility-scoped selections are then dropped (they belong elsewhere).
  //
  // On the EDIT route (/reservations/:id/edit) the draft is only valid when
  // it was seeded for THIS reservation by the detail page; anything else
  // redirects back to the reservation. Conversely, an edit draft must never
  // leak onto the /new route as a fresh booking.
  const initial = useMemo(() => {
    const routeEditId = routeId != null && routeId !== '' ? Number(routeId) : null
    const draft = loadDraft(publicFlow)
    if (publicEditReference) {
      if (draft?.editingReservationId != null) {
        return {
          draft,
          facilityId: draft.facilityId,
          editId: draft.editingReservationId,
          invalidEdit: false,
        }
      }
      return { draft: null, facilityId: null, editId: null, invalidEdit: true }
    }
    const param = searchParams.get('facility')
    const paramFacilityId = param ? Number(param) : null
    if (routeEditId != null) {
      if (draft && draft.editingReservationId === routeEditId) {
        return { draft, facilityId: draft.facilityId, editId: routeEditId, invalidEdit: false }
      }
      return { draft: null, facilityId: null, editId: routeEditId, invalidEdit: true }
    }
    const fresh = draft && draft.editingReservationId == null ? draft : null
    if (!fresh) return { draft: null, facilityId: paramFacilityId, editId: null, invalidEdit: false }
    if (paramFacilityId == null || fresh.facilityId === paramFacilityId) {
      return {
        draft: fresh,
        facilityId: fresh.facilityId ?? paramFacilityId,
        editId: null,
        invalidEdit: false,
      }
    }
    return {
      draft: {
        ...fresh,
        facilityId: paramFacilityId,
        items: {},
        operatorSelections: {},
        userEditedItems: [],
      },
      facilityId: paramFacilityId,
      editId: null,
      invalidEdit: false,
    }
    // Read once on entry: the ?facility= param and the stored draft are the
    // wizard's starting point, not something to re-evaluate on every render.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])
  const restored = initial.draft

  // Public booker organization selection restored from the draft — only for
  // the requester type this route actually reserves for, so an internal
  // selection can never leak into an external request (or vice versa).
  const restoredPublicRequester =
    publicFlow && restored?.publicRequester?.requesterType === publicRequesterType
      ? restored.publicRequester
      : null

  // A rebook / "request new schedule" opens this same wizard from an expired
  // reservation. The schedule is intentionally blank (a new, still-available
  // slot must be chosen); everything else is prefilled by the draft.
  const rebookedFromId = restored?.rebookedFromId ?? null
  const isRebook = rebookedFromId != null

  // EDIT MODE: revising an existing reservation that is awaiting review (the
  // "administrator requested changes" flow). The schedule is prefilled — the
  // requester adjusts the booking in place and resubmits it.
  const editingId = initial.editId
  const isEditing = editingId != null
  const changeRequest = restored?.changeRequest ?? null

  // Direct entry to the edit route without a matching draft (stale or absent
  // sessionStorage): repair by returning to the reservation's detail page.
  useEffect(() => {
    if (initial.invalidEdit && publicEditReference) {
      navigate(`/track-reservation?reservation_id=${encodeURIComponent(publicEditReference)}`, { replace: true })
      return
    }
    if (initial.invalidEdit && editingId != null) {
      navigate(`/reservations/${editingId}`, { replace: true })
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  const [step, setStep] = useState(0)
  const [facilityId, setFacilityId] = useState<number | null>(() => initial.facilityId)
  const [date, setDate] = useState<Date | null>(() =>
    restored?.dateISO ? new Date(`${restored.dateISO}T00:00:00`) : null,
  )
  // A new schedule starts at the system-wide earliest slot (8:00 AM). A valid
  // restored draft selection is preserved; an empty one falls back to 8:00.
  const [startTime, setStartTime] = useState(restored?.startTime || EARLIEST_START_TIME)
  const [endTime, setEndTime] = useState(restored?.endTime ?? '')
  const [details, setDetails] = useState<EventDetailsDraft>(restored?.details ?? EMPTY_DETAILS)
  const [contact, setContact] = useState<ContactDraft>(
    restored?.contact ?? { name: '', phone: '' },
  )
  const [approvalLetterFile, setApprovalLetterFile] = useState<File | null>(null)
  const [items, setItems] = useState<Record<number, number>>(restored?.items ?? {})
  const [resourceAvailabilityAdjusted, setResourceAvailabilityAdjusted] = useState(false)
  // Operator/service opt-in per equipment id (e.g. the Gymnasium sound system
  // operator). Only resources the facility marks operator-available appear.
  const [operatorSelections, setOperatorSelections] = useState<Record<number, boolean>>(
    restored?.operatorSelections ?? {},
  )
  // Equipment ids the requester has manually adjusted. Their quantity is kept
  // across recalculation — suggestions never overwrite user edits.
  const [userEditedItems, setUserEditedItems] = useState<Set<number>>(
    () => new Set(restored?.userEditedItems ?? []),
  )
  const [stepError, setStepError] = useState<string | null>(null)
  // Bumped on a failed Continue so the Details step can focus the first error.
  const [focusAttempt, setFocusAttempt] = useState(0)
  const [submitted, setSubmitted] = useState<ReservationDetail | PublicReservationSubmission | null>(null)
  const [queuedOffline, setQueuedOffline] = useState(false)
  const [editOTP, setEditOTP] = useState<{
    session: string
    expiresAt: string
    resendAvailableAt: string
    emailHint: string
  } | null>(null)
  const [editOTPCode, setEditOTPCode] = useState('')
  const [editOTPError, setEditOTPError] = useState('')
  const [editOTPLoading, setEditOTPLoading] = useState(false)
  const [editOTPNow, setEditOTPNow] = useState(Date.now())
  const [editOTPSuccess, setEditOTPSuccess] = useState(false)

  useEffect(() => {
    if (!editOTP) return
    const timer = window.setInterval(() => setEditOTPNow(Date.now()), 1000)
    return () => window.clearInterval(timer)
  }, [editOTP])

  // Requester identification — administrators choose who the reservation is
  // FOR (campus user or external organization). Non-admins are always their
  // own requester, so the whole step is skipped for them — and in edit mode
  // the requester is fixed by the stored reservation (the backend refuses to
  // change identity on resubmission), so the step never appears either.
  const [requesterType, setRequesterType] = useState<'CAMPUS' | 'EXTERNAL'>(
    () =>
      (publicFlow ? publicRequesterType : undefined) ??
      restored?.rebooker?.type ??
      (restored?.editRequesterType === 'EXTERNAL' ? 'EXTERNAL' : 'CAMPUS'),
  )
  const [adminOrganization, setAdminOrganization] = useState<Organization | InternalOrganization | null>(null)
  const [adminOrganizationId, setAdminOrganizationId] = useState('')
  // An admin-typed external organization that does not exist yet. It has no
  // id: the backend creates (or reuses) the record when the reservation is
  // saved, so the admin never has to visit the Manage Organizations page.
  const [adminOrganizationIsNew, setAdminOrganizationIsNew] = useState(false)
  // One stable idempotency key per administrator submission intent. Restored
  // from the draft so a retry/refresh reuses it instead of creating a second
  // reservation and sending its approval letter again.
  const [submissionKey] = useState(() => restored?.submissionKey ?? newSubmissionKey())
  const [organizationSearch, setOrganizationSearch] = useState('')
  const [external, setExternal] = useState(
    () =>
      restored?.rebooker?.external ??
      restoredPublicRequester?.external ??
      EMPTY_EXTERNAL,
  )
  // Internal (account-free) requests pick from the registered, active campus
  // organizations; the id is submitted so the reservation links the real record.
  const [internalOrganizationId, setInternalOrganizationId] = useState(
    () => restoredPublicRequester?.internalOrganizationId ?? '',
  )
  const { data: internalOrganizations } = useInternalOrganizations(
    publicFlow && requesterType === 'CAMPUS',
  )
  const selectedInternalOrganization = internalOrganizations?.find(
    (organization) => String(organization.id) === internalOrganizationId,
  )
  // Single-use token issued only after a returning booker verifies the email
  // code. Sent with the reservation so the backend can refresh the saved
  // organization/representative records after a successful submission.
  const [bookerSession, setBookerSession] = useState('')
  // The event approval letter is optional for every reservation, internal or
  // external. Staff and public requesters choose the requester type
  // explicitly; a signed-in external organization member books for their own
  // organization, which the backend derives from the account profile. External
  // reservations do not use the requester letter, so the field is only shown
  // for internal ones.
  const requesterIsExternal =
    isAdmin || publicFlow
      ? requesterType === 'EXTERNAL'
      : user?.affiliation === 'EXTERNAL_ORGANIZATION'
  const showApprovalLetter = !isEditing && !requesterIsExternal
  // Leaving the internal flow removes the upload field: drop any chosen file so
  // it can never be submitted on behalf of an external reservation.
  useEffect(() => {
    if (!showApprovalLetter) setApprovalLetterFile(null)
  }, [showApprovalLetter])
  // In edit mode the requester step never renders, so the step list is the
  // campus one for everyone.
  const steps = publicFlow && !isEditing ? PUBLIC_STEPS : isEditing ? CAMPUS_STEPS : isAdmin ? ADMIN_STEPS : CAMPUS_STEPS
  const stepKey: StepKey = steps[Math.min(step, steps.length - 1)].key

  const { data: facilities } = useFacilities(undefined, publicFlow)
  const dateISO = date ? format(date, 'yyyy-MM-dd') : ''
  const participantsRaw = Number(details.expectedParticipants)
  const participants = Number.isFinite(participantsRaw) && participantsRaw > 0 ? participantsRaw : 0
  const equipmentParams = useMemo(() => {
    const params: Record<string, string> = {}
    if (dateISO) params.date = dateISO
    if (startTime) params.start = startTime
    if (endTime) params.end = endTime
    return params
  }, [dateISO, startTime, endTime])
  // Resources come from the SELECTED FACILITY, not a global equipment list.
  // The backend is the source of truth; changing the facility replaces the
  // list. Availability reflects the date/time window when set.
  const {
    data: resourcesData,
    isFetching: resourcesLoading,
    isError: resourcesError,
  } = useFacilityResources(
    facilityId,
    Object.keys(equipmentParams).length ? equipmentParams : undefined,
    publicFlow,
  )
  const resourcesReady = Boolean(
    facilityId != null &&
      resourcesData?.facility_id === facilityId &&
      !resourcesLoading &&
      !resourcesError,
  )
  const resources = resourcesReady ? resourcesData?.resources ?? [] : []
  const equipment = useMemo<ReservableResource[]>(
    () =>
      resources.map((resource) => ({
        id: resource.equipment_id,
        name: resource.name,
        category: resource.category,
        description: resource.description || resource.equipment_description,
        total_quantity: resource.total_quantity,
        unit: resource.unit,
        status: resource.equipment_status,
        status_label: resource.status_label,
        allocation_type: resource.allocation_type,
        image: resource.image,
        images: resource.images,
        availability: resource.availability,
      })),
    [resources],
  )
  const operatorConfig = useMemo<Record<number, OperatorConfig>>(() => {
    const config: Record<number, OperatorConfig> = {}
    for (const resource of resources) {
      if (resource.operator_available || resource.operator_required) {
        config[resource.equipment_id] = {
          available: resource.operator_available,
          required: resource.operator_required,
          fee: resource.operator_fee,
        }
      }
    }
    return config
  }, [resources])

  const availabilityCheck = useAvailabilityCheck(publicFlow)
  // Availability, conflicts and submission are computed by Django: none of
  // them can be answered from the local backup. While the backend is
  // unreachable the wizard refuses to continue or submit.
  const { online } = useOffline()
  const createReservation = useCreateReservation(publicFlow)

  const today = manilaCalendarDate()
  // Only past dates are invalid. Today IS bookable, but dates within the
  // 2-day cancellation window (today/tomorrow) trigger a non-cancellable
  // policy notice (the backend enforces the same rule).
  const dateInvalid = date != null && date < today
  const dayDiff = date != null ? Math.round((date.getTime() - today.getTime()) / 86_400_000) : -1
  const inCancellationWindow = dayDiff >= 0 && dayDiff <= 1
  const scheduleComplete = Boolean(facilityId && date && startTime && endTime)
  // A member of an organization that is not Approved cannot continue or
  // submit at all — the backend enforces this regardless, but say so up front.
  // An EDIT always proceeds: the reservation was already accepted, and the
  // backend does not gate resubmission on organization status.
  const canCreateReservations = publicFlow || (user?.can_create_reservations ?? true)
  const canProceed = isEditing || canCreateReservations

  const facility = facilities?.find((item) => item.id === facilityId)

  // ------------------------------------------------------------------
  // Contact person — prefilled from the profile / most recent reservation
  // ------------------------------------------------------------------
  // The organization is never typed: it always comes from the account (or,
  // for staff, from the selected campus requester).
  const accountOrganization = useMemo(() => {
    // Managed internal organizations carry a display_name of the form
    // "CAS — College of Arts and Sciences"; prefer it so the "Reserving as"
    // line and the reservation snapshot a human-readable value.
    const linked =
      user?.organization_ref?.display_name?.trim() ||
      user?.organization_ref?.organization_name?.trim()
    return linked || user?.organization?.trim() || ''
  }, [user])
  const reservingAs = isEditing
    ? // The stored organization snapshot — identity is not editable on resubmit.
      restored?.editOrganization ?? ''
    : publicFlow
      ? requesterType === 'CAMPUS'
        ? selectedInternalOrganization?.organization_name ?? ''
        : external.organization.trim()
      : isAdmin
      ? adminOrganization?.organization_name.trim() || ''
      : accountOrganization

  // The requester's own most recent reservation carries the last phone number
  // they used — the only place a phone number is stored (there is no phone
  // field on the account, by design).
  const myReservations = useReservations({ requester: user?.id, page: 1 }, Boolean(user?.id) && !publicFlow)
  const contactPrefilled = useRef(false)
  useEffect(() => {
    if (!user) return
    setContact((current) =>
      current.name ? current : { ...current, name: user.display_name || user.username },
    )
  }, [user])
  useEffect(() => {
    if (!user || contactPrefilled.current || isEditing) return
    if (!myReservations.isSuccess && !myReservations.isError) return
    contactPrefilled.current = true
    const lastPhone = (myReservations.data?.results ?? []).find(
      (reservation) => reservation.requester_id === user.id && reservation.contact_phone,
    )?.contact_phone
    if (!lastPhone) return
    setContact((current) => (current.phone ? current : { ...current, phone: lastPhone }))
  }, [user, isEditing, myReservations.isSuccess, myReservations.isError, myReservations.data])

  // ------------------------------------------------------------------
  // Details validation (single source of truth for the Continue gate)
  // ------------------------------------------------------------------
  const fieldErrors = useMemo(
    () =>
      reservationFieldErrors({
        details,
        contact,
        capacity: facility?.capacity ?? 0,
        facilityName: facility?.name ?? '',
      }),
    [details, contact, facility],
  )
  const missingDetails = useMemo(() => missingFieldLabels(fieldErrors), [fieldErrors])

  // ------------------------------------------------------------------
  // Suggested resources (backend rules + facility and schedule availability)
  // ------------------------------------------------------------------
  const {
    suggestions,
    loading: suggestionsLoading,
    error: suggestionsError,
    missingDetails: suggestionsMissingDetails,
    recommendedIds,
    ignore: ignoreSuggestion,
  } = useSuggestedResources({
    // Only fetch while the step that shows the suggestions is on screen — the
    // recommender takes the free-text purpose/notes, so it must not fire on
    // every keystroke while the requester is still on an earlier step.
    active: stepKey === 'details',
    eventType: details.eventType,
    eventName: details.eventName,
    participants,
    equipment,
    facilityId,
    dateISO,
    startTime,
    endTime,
    purpose: details.purpose,
    staffNotes: details.staffNotes,
    requesterType,
    publicReservation: publicFlow,
  })

  const itemsList = useMemo<SubmitItems[]>(
    () =>
      Object.entries(items).map(([equipmentId, quantity]) => {
        const id = Number(equipmentId)
        const config = operatorConfig[id]
        return {
          equipment_id: id,
          quantity,
          // Only send the opt-in/out flag when the facility resource exposes
          // an operator option. Otherwise omit it so the backend applies the
          // configured schedule-based Sound System / LED Wall operator fee.
          ...(config
            ? { operator: operatorSelections[id] ?? Boolean(config.required) }
            : {}),
        }
      }),
    [items, operatorSelections, operatorConfig],
  )

  // Changing the facility replaces its resource list: clear any selection made
  // for the previous facility so Gymnasium resources never linger for the AVR.
  // The very first run is skipped: on mount the items were restored from the
  // draft and belong to the restored facility.
  const facilityResetDone = useRef(false)
  useEffect(() => {
    if (!facilityResetDone.current) {
      facilityResetDone.current = true
      return
    }
    setItems({})
    setOperatorSelections({})
    setUserEditedItems(new Set())
  }, [facilityId])

  // A schedule change may have a cached resource response while the backend
  // refresh is in flight. Ignore that snapshot, then clamp existing picks to
  // the availability returned for the current facility/date/time.
  useEffect(() => {
    setResourceAvailabilityAdjusted(false)
  }, [facilityId, dateISO, startTime, endTime])

  useEffect(() => {
    if (!resourcesReady || !scheduleComplete) return
    const availableByEquipment: Record<number, number> = {}
    for (const resource of resources) {
      availableByEquipment[resource.equipment_id] = resource.availability.available
    }
    const nextItems = clampItemsToAvailability(items, availableByEquipment)
    if (JSON.stringify(nextItems) === JSON.stringify(items)) return
    setItems(nextItems)
    setOperatorSelections((current) =>
      Object.fromEntries(
        Object.entries(current).filter(([id]) => nextItems[Number(id)] != null),
      ),
    )
    setResourceAvailabilityAdjusted(true)
  }, [resourcesReady, resources, items, scheduleComplete])

  // ------------------------------------------------------------------
  // Availability state machine
  //
  // "Not yet checked" (IDLE) must never be confused with "checked and
  // available" (AVAILABLE). The request is derived from exactly the inputs
  // that affect availability (facility, date, start/end time, resources), so
  // ANY change produces a new request key and immediately invalidates the
  // previous result — a stale report can never authorise Continue.
  // ------------------------------------------------------------------
  const availabilityRequest = useMemo(() => {
    if (!scheduleComplete || dateInvalid || facilityId == null) return null
    return {
      facility_id: facilityId,
      date: dateISO,
      start_time: startTime,
      end_time: endTime,
      items: itemsList,
      // Trusted server-side: only staff can actually enable external fees.
      requester_type: requesterType,
      // Authenticated edit checks may privately exclude the reservation being
      // changed. Public checks cannot accept an exclude_id; pending requests
      // do not reserve availability, and submit revalidates on the server.
      exclude_id: publicEditReference ? undefined : editingId ?? undefined,
    }
  }, [
    scheduleComplete,
    dateInvalid,
    facilityId,
    dateISO,
    startTime,
    endTime,
    itemsList,
    requesterType,
    editingId,
  ])

  const availabilityKey = useMemo(
    () => (availabilityRequest ? JSON.stringify(availabilityRequest) : null),
    [availabilityRequest],
  )

  const [availabilityStatus, setAvailabilityStatus] = useState<AvailabilityStatus>('IDLE')
  const [availabilityReport, setAvailabilityReport] = useState<AvailabilityCheckResult | null>(null)
  // Latest request key. A response that resolves after the inputs have changed
  // belongs to a superseded configuration and must be discarded.
  const availabilityKeyRef = useRef<string | null>(null)

  useEffect(() => {
    availabilityKeyRef.current = availabilityKey
    if (!availabilityRequest) {
      // Incomplete or invalid schedule → there is nothing to check yet.
      setAvailabilityStatus('IDLE')
      setAvailabilityReport(null)
      return
    }
    // Invalidate whatever was on screen: the previous result no longer
    // describes this configuration, so it is unchecked until the new
    // response lands.
    setAvailabilityStatus('CHECKING')
    setAvailabilityReport(null)

    let cancelled = false
    const timer = window.setTimeout(() => {
      availabilityCheck.mutate(availabilityRequest, {
        onSuccess: (data) => {
          if (cancelled || availabilityKeyRef.current !== availabilityKey) return
          setAvailabilityReport(data)
          setAvailabilityStatus(data.overall.ok ? 'AVAILABLE' : 'UNAVAILABLE')
        },
        onError: () => {
          if (cancelled || availabilityKeyRef.current !== availabilityKey) return
          setAvailabilityReport(null)
          setAvailabilityStatus('ERROR')
        },
      })
    }, 350)
    return () => {
      cancelled = true
      window.clearTimeout(timer)
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [availabilityKey])

  // ------------------------------------------------------------------
  // Draft persistence — restored on mount, saved on every change
  // ------------------------------------------------------------------
  useEffect(() => {
    if (isEditing && editOTP) {
      clearDraft(publicFlow)
      return
    }
    saveDraft({
      facilityId,
      dateISO,
      startTime,
      endTime,
      details,
      contact,
      items,
      operatorSelections,
      userEditedItems: [...userEditedItems],
      stepKey,
      submissionKey,
      // Preserve the rebook lineage across a refresh mid-wizard.
      rebookedFromId,
      rebooker: restored?.rebooker ?? null,
      // ...and the edit session (id + change-request banner) likewise.
      editingReservationId: editingId,
      changeRequest: restored?.changeRequest ?? null,
      editRequesterType: restored?.editRequesterType ?? null,
      editOrganization: restored?.editOrganization ?? '',
      // Public bookers keep the organization they chose (or that the verified
      // returning-booker lookup filled in) across a refresh mid-wizard.
      publicRequester: publicFlow
        ? { requesterType, internalOrganizationId, external }
        : restored?.publicRequester ?? null,
    }, publicFlow)
  }, [
    facilityId,
    dateISO,
    startTime,
    endTime,
    details,
    contact,
    items,
    operatorSelections,
    userEditedItems,
    stepKey,
    submissionKey,
    publicFlow,
    isEditing,
    editOTP,
    requesterType,
    internalOrganizationId,
    external,
  ])

  // Restore the step once the account is known (the step list differs for
  // staff, so this must wait for auth to settle).
  const stepRestored = useRef(false)
  useEffect(() => {
    if (stepRestored.current || authLoading) return
    stepRestored.current = true
    const index = steps.findIndex((item) => item.key === restored?.stepKey)
    if (index > 0) setStep(index)
  }, [authLoading, steps, restored])

  // ------------------------------------------------------------------
  // Actions
  // ------------------------------------------------------------------
  function toggleOperator(equipmentId: number, selected: boolean) {
    setOperatorSelections((current) => ({ ...current, [equipmentId]: selected }))
  }

  function setQuantity(equipmentId: number, quantity: number, available: number) {
    setUserEditedItems((current) => new Set(current).add(equipmentId))
    setItems((current) => {
      const next = { ...current }
      if (quantity <= 0) delete next[equipmentId]
      else next[equipmentId] = Math.min(quantity, available)
      return next
    })
  }

  /** Suggested resources are opt-in and stay within the backend-verified quantity. */
  function addSuggestion(equipmentId: number, suggestedQuantity: number, available: number) {
    setUserEditedItems((current) => new Set(current).add(equipmentId))
    setItems((current) => ({ ...current, [equipmentId]: Math.min(suggestedQuantity, available) }))
  }

  function useAlternative(alternative: AlternativeSlot) {
    setDate(new Date(`${alternative.date}T00:00:00`))
    setStartTime(alternative.start_time)
    setEndTime(alternative.end_time)
  }

  const availabilityOk = availabilityStatus === 'AVAILABLE'

  /**
   * Availability wording. The backend is the only authority for availability,
   * so an unreachable API is reported as such instead of the generic retry
   * message — the user must not read a failed check as "nothing is holding
   * these slots".
   */
  const availabilityMessage =
    availabilityStatus === 'ERROR' && !online
      ? "You're offline — availability must be checked online. Nothing was changed."
      : AVAILABILITY_STATUS_MESSAGE[availabilityStatus]
  const scheduleStepIndex = steps.findIndex((item) => item.key === 'schedule')

  // Once the step is valid again, an old "complete these fields" banner is
  // stale — clear it so the footer never nags about work already done.
  useEffect(() => {
    if (
      stepError &&
      stepKey === 'details' &&
      missingDetails.length === 0 &&
      availabilityOk
    ) {
      setStepError(null)
    }
  }, [stepError, stepKey, missingDetails, availabilityOk])

  // Administrator-created internal organization reservation: the recipient
  // email must be present and valid (pre-filled from the organization record
  // when it has one, otherwise entered by the administrator).
  const adminInternalOrganization =
    isAdmin && requesterType === 'CAMPUS' && adminOrganization && !adminOrganizationIsNew
      ? adminOrganization
      : null
  const adminRecipientEmail = external.contact_email.trim()
  const adminRecipientEmailValid = /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(adminRecipientEmail)
  const adminRecipientEmailOk = !adminInternalOrganization || adminRecipientEmailValid
  const adminRecipientEmailMissing =
    Boolean(adminInternalOrganization) && !adminRecipientEmail

  // Final submission additionally re-validates on the backend (HTTP 409 on
  // conflict), but the button stays disabled until a check for the CURRENT
  // configuration has actually succeeded.
  const canSubmit =
    scheduleComplete &&
    !dateInvalid &&
    canProceed &&
    availabilityOk &&
    resourcesReady &&
    adminRecipientEmailOk

  // A new reservation reached the review step while online, then the backend
  // became unreachable. It can be saved locally and submitted later; the
  // backend revalidates availability when it synchronizes, so this is never an
  // approval and never reserves the slot. Editing an existing reservation is
  // deliberately NOT queueable (it requires the server's OTP/version checks).
  const canQueueOffline =
    !online &&
    !publicFlow &&
    !isEditing &&
    scheduleComplete &&
    !dateInvalid &&
    canProceed

  // Per-step Continue gate. Required fields must be valid AND, on the steps
  // where availability matters, the check must have succeeded for the current
  // configuration. Users not allowed to reserve (e.g. a pending external
  // organization) can never continue regardless of availability.
  const requesterBlockedReasons = publicFlow && !isAdmin
    ? publicRequesterValidationErrors({
        requesterType,
        organizationId: internalOrganizationId,
        organizationName: external.organization,
        organizationType: external.organization_type,
        contactEmail: external.contact_email,
      })
    : []
  const requesterStepValid = !isAdmin
    ? publicFlow
      ? requesterBlockedReasons.length === 0
      : true
    : Boolean(adminOrganizationId || adminOrganizationIsNew) && adminRecipientEmailOk
  const requesterBlockedReason = requesterBlockedReasons.join(' ')
  const stepFieldsValid =
    stepKey === 'requester'
      ? requesterStepValid
      : stepKey === 'facility'
        ? facilityId != null
        : stepKey === 'schedule'
          ? scheduleComplete && !dateInvalid
          : stepKey === 'details'
            ? missingDetails.length === 0
            : true
  const availabilityRequired = stepKey === 'schedule' || stepKey === 'details'
  const canContinue =
    canProceed &&
    stepFieldsValid &&
    (!availabilityRequired || (availabilityOk && resourcesReady))

  // Always keep a human-readable reason for a disabled Continue available.
  const continueBlockedReason = !canProceed
    ? user?.reservation_block_reason ||
      'Your organization must be approved before you can reserve a facility.'
    : stepKey === 'requester' && publicFlow && !isAdmin && !requesterStepValid
      ? requesterBlockedReason
    : availabilityRequired && resourcesError
      ? 'Equipment availability could not be refreshed. Change the schedule or reload before continuing.'
    : availabilityRequired && !resourcesReady
      ? 'Refreshing equipment availability for the selected schedule.'
    : availabilityRequired && !availabilityOk
      ? availabilityMessage
      : stepKey === 'details' && missingDetails.length > 0
        ? `Complete these fields: ${missingDetails.join(', ')}.`
        : stepKey === 'facility' && facilityId == null
          ? 'Select a facility to continue.'
          : stepKey === 'schedule' && !scheduleComplete
            ? 'Choose a date, start time, and end time to continue.'
            : undefined

  /**
   * Advance one step. Members of an unapproved external organization are
   * blocked outright (the Continue button is disabled for them too). For
   * everyone else, a step's missing requirements surface inline validation
   * feedback instead of silently blocking the button, so the user always
   * knows what to do next.
   */
  function goNext() {
    // External organizations must be APPROVED before any step can proceed.
    // The Continue button is disabled, but guard here too so the rule holds
    // even if the disabled state is bypassed with dev tools.
    if (!canProceed) {
      setStepError(
        user?.reservation_block_reason ||
          'Your organization must be approved by an administrator before you can reserve a facility.',
      )
      return
    }
    if (stepKey === 'requester' && isAdmin && !adminOrganizationId && !adminOrganizationIsNew) {
      setStepError('Search for an existing organization or add a new one to continue.')
      return
    }
    if (stepKey === 'requester' && isAdmin && !adminRecipientEmailOk) {
      setStepError(
        adminRecipientEmailMissing
          ? 'This organization does not have a configured email address. Enter an email address to continue.'
          : 'Enter a valid email address to receive the reservation confirmation and approval documents.',
      )
      return
    }
    if (stepKey === 'requester' && publicFlow && !requesterStepValid) {
      setStepError(requesterBlockedReason ?? 'Complete the required organization details.')
      return
    }
    if (stepKey === 'facility' && facilityId == null) {
      setStepError('Select a facility to continue.')
      return
    }
    if (stepKey === 'schedule' && !scheduleComplete) {
      setStepError('Choose a date, start time, and end time to continue.')
      return
    }
    if (stepKey === 'schedule' && dateInvalid) {
      setStepError('Please choose a future date.')
      return
    }
    if (stepKey === 'schedule' && !availabilityOk) {
      setStepError(availabilityMessage)
      return
    }
    if (stepKey === 'details' && missingDetails.length > 0) {
      setStepError(`Complete the highlighted fields to continue: ${missingDetails.join(', ')}.`)
      // Focus + scroll to the first invalid field (handled in DetailsStep).
      setFocusAttempt((attempt) => attempt + 1)
      return
    }
    if (stepKey === 'details' && !availabilityOk) {
      setStepError(availabilityMessage)
      return
    }
    setStepError(null)
    setStep(step + 1)
  }

  function goBack() {
    setStepError(null)
    if (step === 0) {
      navigate(isEditing && editingId != null ? `/reservations/${editingId}` : publicFlow ? '/reserve' : '/reservations')
    } else {
      setStep(step - 1)
    }
  }

  /** Jump to the step that owns a read-only value shown on Review. */
  function goToStep(key: StepKey) {
    const index = steps.findIndex((item) => item.key === key)
    if (index >= 0 && index < step) {
      setStepError(null)
      setStep(index)
    }
  }

  async function submit() {
    // Defence in depth: the backend re-validates availability on submit and
    // returns 409, but never send a request for a configuration that has not
    // passed the current availability check.
    if ((!canSubmit && !canQueueOffline) || facilityId == null || missingDetails.length > 0) return
    if (!adminRecipientEmailOk) {
      setStepError('Enter a valid email address for the organization recipient.')
      setStep(0)
      return
    }
    const draft: WizardDraft = {
      facilityId,
      dateISO,
      startTime,
      endTime,
      details,
      contact,
      items,
      operatorSelections,
      userEditedItems: [...userEditedItems],
      stepKey,
    }

    // EDIT: the server stores this validated proposal encrypted and applies
    // it only after the requester verifies the email code.
    if (isEditing) {
      if (isStaff && !publicEditReference) {
        setEditOTPLoading(true)
        setStepError(null)
        try {
          const reservation = await endpoints.resubmitReservation(
            editingId!,
            toResubmitPayload(draft, { items: itemsList }),
          )
          clearDraft(publicFlow)
          toast('Reservation updated and returned to the GSU review queue.')
          navigate(`/reservations/${reservation.id}`)
        } catch (error) {
          if (error instanceof ApiError && error.status === 409 && error.data) {
            const data = error.data as { availability?: AvailabilityCheckResult }
            if (data.availability) {
              setAvailabilityReport(data.availability)
              setAvailabilityStatus(data.availability.overall.ok ? 'AVAILABLE' : 'UNAVAILABLE')
              if (scheduleStepIndex >= 0) setStep(scheduleStepIndex)
            }
          }
          toast(validationMessage(error, 'Unable to update the reservation. Please review your changes.'), 'error')
        } finally {
          setEditOTPLoading(false)
        }
        return
      }
      setEditOTPLoading(true)
      setStepError(null)
      try {
        const payload = toResubmitPayload(draft, { items: itemsList })
        const response = publicEditReference
          ? await endpoints.requestPublicReservationEditOTP(publicEditReference, payload)
          : await endpoints.requestReservationEditOTP(editingId!, payload)
        if (!response.verification_session) {
          throw new Error('The server did not start an email verification session.')
        }
        setEditOTP({
          session: response.verification_session,
          expiresAt: response.expires_at,
          resendAvailableAt: response.resend_available_at,
          emailHint: response.email_hint ?? '',
        })
        setEditOTPCode('')
        setEditOTPError('')
      } catch (error) {
        if (error instanceof ApiError && error.status === 409 && error.data) {
          const data = error.data as { availability?: AvailabilityCheckResult }
          if (data.availability) {
            setAvailabilityReport(data.availability)
            setAvailabilityStatus(data.availability.overall.ok ? 'AVAILABLE' : 'UNAVAILABLE')
            if (scheduleStepIndex >= 0) setStep(scheduleStepIndex)
          }
        }
        toast(validationMessage(error, 'Unable to start email verification. Please review your changes.'), 'error')
      } finally {
        setEditOTPLoading(false)
      }
      return
    }

    const isExternalRequester = (isAdmin || publicFlow) && requesterType === 'EXTERNAL'
    const payload = {
      ...(bookerSession && publicFlow
        ? { booker_session: bookerSession }
        : {}),
      ...toCreateReservationPayload(draft, {
        items: itemsList,
        // The backend resolves the same value from the authenticated user;
        // sending it only keeps the payload self-describing.
        organization: isExternalRequester ? external.organization : reservingAs,
        ...(isAdmin
          ? adminOrganizationIsNew
            ? {}
            : {
                organizationId: Number(adminOrganizationId),
                contactEmail: external.contact_email,
              }
          : publicFlow && requesterType === 'CAMPUS'
          ? {
              contactEmail: external.contact_email,
              organizationId: Number(internalOrganizationId) || undefined,
            }
          : {}),
        ...(isExternalRequester
          ? { external: { ...external, contact_person: publicFlow ? contact.name.trim() : external.contact_person } }
          : {}),
      }),
      ...(isAdmin ? { client_request_id: submissionKey } : {}),
      ...(approvalLetterFile ? { approval_letter_image: approvalLetterFile } : {}),
    }

    // Offline: persist the request in IndexedDB instead of attempting a
    // request that cannot reach Django. It stays a LOCAL pending item until
    // the queue synchronizes it and the backend confirms a reservation id.
    if (!online) {
      if (!user) return
      try {
        await enqueueReservationCreate(user.id, payload)
        clearDraft(publicFlow)
        setQueuedOffline(true)
        document.querySelector('main')?.scrollTo({ top: 0 })
      } catch {
        setStepError(
          'This reservation could not be saved on this device. Check that browser storage is available and try again.',
        )
      }
      return
    }

    createReservation.mutate(payload, {
      onSuccess: (reservation) => {
        clearDraft(publicFlow)
        setSubmitted(reservation)
        document.querySelector('main')?.scrollTo({ top: 0 })
      },
      onError: (error) => {
        // The backend refused the create because the facility/resources are
        // no longer available (someone else booked first). Surface that
        // report and send the requester back to the schedule step.
        if (error instanceof ApiError && error.status === 409 && error.data) {
          const data = error.data as { availability?: AvailabilityCheckResult }
          if (data.availability) {
            setAvailabilityReport(data.availability)
            setAvailabilityStatus(data.availability.overall.ok ? 'AVAILABLE' : 'UNAVAILABLE')
            if (scheduleStepIndex >= 0) setStep(scheduleStepIndex)
          }
        }
        const message = validationMessage(error, 'Unable to submit reservation. Please review the request.')
        setStepError(message)
        toast(message, 'error')
      },
    })
  }

  async function verifyEditCode() {
    if (!editOTP || editingId == null || editOTPLoading || editOTPCode.length !== 6) return
    setEditOTPLoading(true)
    setEditOTPError('')
    try {
      if (publicEditReference) {
        await endpoints.verifyPublicReservationEditOTP(publicEditReference, editOTP.session, editOTPCode)
      } else {
        await endpoints.verifyReservationEditOTP(editingId, editOTP.session, editOTPCode)
      }
      clearDraft(publicFlow)
      if (!publicEditReference) {
        await queryClient.invalidateQueries({ queryKey: ['reservation', editingId] })
        await queryClient.invalidateQueries({ queryKey: ['reservations'] })
      }
      setEditOTPSuccess(true)
      toast('Reservation updated and returned to the GSU review queue.')
    } catch (error) {
      setEditOTPError(validationMessage(error, 'Unable to verify this code. Please try again.'))
    } finally {
      setEditOTPLoading(false)
    }
  }

  async function resendEditCode() {
    if (!editOTP || editingId == null || editOTPLoading) return
    setEditOTPLoading(true)
    setEditOTPError('')
    try {
      const response = publicEditReference
        ? await endpoints.resendPublicReservationEditOTP(publicEditReference, editOTP.session)
        : await endpoints.resendReservationEditOTP(editingId!, editOTP.session)
      setEditOTP((current) => current ? {
        ...current,
        expiresAt: response.expires_at,
        resendAvailableAt: response.resend_available_at,
      } : current)
      setEditOTPCode('')
    } catch (error) {
      setEditOTPError(validationMessage(error, 'Unable to resend the code. Please try again.'))
    } finally {
      setEditOTPLoading(false)
    }
  }

  useEffect(() => {
    if (!editOTPSuccess || (editingId == null && !publicEditReference)) return
    const destination = publicEditReference
      ? `/track-reservation?reservation_id=${encodeURIComponent(publicEditReference)}`
      : `/reservations/${editingId}`
    const timer = window.setTimeout(() => navigate(destination), 900)
    return () => window.clearTimeout(timer)
  }, [editOTPSuccess, editingId, publicEditReference, navigate])

  // ------------------------------------------------------------------
  // Offline queue confirmation — explicitly NOT an official reservation.
  // ------------------------------------------------------------------
  if (queuedOffline) {
    return (
      <div className="mx-auto max-w-xl">
        <Card className="p-8 text-center">
          <span className="mx-auto flex size-14 items-center justify-center rounded-2xl bg-status-pending-bg text-status-pending">
            <WifiOff className="size-7" aria-hidden />
          </span>
          <h1 className="mt-5 text-2xl font-semibold tracking-tight text-ink">
            Saved on this device
          </h1>
          <p className="mx-auto mt-2 max-w-md text-[15px] text-body">
            GSU RESERVE is unreachable, so this request has not been submitted yet. It will
            synchronize automatically when the server is available, and GSU will then review it.
            Nothing is approved and the slot is not reserved until the server confirms it.
          </p>
          <p className="mx-auto mt-3 max-w-md text-sm text-status-pending">
            Keep this browser's site data until synchronization completes — clearing it removes the
            saved request.
          </p>
          <div className="mt-6 flex flex-wrap justify-center gap-3">
            <Link
              to="/offline"
              className="inline-flex h-10 items-center rounded-lg bg-brand px-4 text-sm font-medium text-white transition-opacity hover:opacity-90"
            >
              View saved changes
            </Link>
            <Link
              to="/reservations"
              className="inline-flex h-10 items-center rounded-lg border border-line bg-surface px-4 text-sm font-medium text-ink hover:border-line-strong"
            >
              Back to reservations
            </Link>
          </div>
        </Card>
      </div>
    )
  }

  // ------------------------------------------------------------------
  // Post-submit confirmation (uses the backend's actual status)
  // ------------------------------------------------------------------
  if (submitted) {
    const approved = submitted.status === 'APPROVED'
    return (
      <div className="mx-auto max-w-xl">
        <Card className="p-8 text-center">
          <span
            className={`mx-auto flex size-14 items-center justify-center rounded-2xl ${
              approved ? 'bg-status-available-bg text-status-available' : 'bg-brand-soft text-brand'
            }`}
          >
            <CheckCircle2 className="size-7" aria-hidden />
          </span>
          <h1 className="mt-5 text-2xl font-semibold tracking-tight text-ink">
            {approved ? 'Reservation approved' : 'Reservation submitted'}
          </h1>
          <p className="mx-auto mt-2 max-w-sm text-[15px] text-body">
            {approved
              ? 'Your reservation has been automatically approved and confirmed. A confirmation email will be sent to your registered email address.'
              : publicFlow
                ? 'Your request has been submitted for GSU review. Keep your reservation ID for your records.'
                : 'Your reservation has been submitted for approval. A confirmation email will be sent to your registered email address, and you will be notified once GSU reviews it.'}
          </p>
          <div className="mt-4 flex justify-center">
            {approved ? (
              <Badge tone="emerald">Approved</Badge>
            ) : (
              <Badge tone="amber">Pending approval</Badge>
            )}
          </div>
          {isAdmin && submitted.requester_type === 'EXTERNAL' && (
            <>
              {submitted.generated_approval_status === 'FAILED' && (
                <p role="alert" className="mx-auto mt-4 max-w-lg rounded-xl border border-status-rejected/25 bg-status-rejected-bg p-4 text-left text-sm leading-6 text-status-rejected">
                  The reservation was created and approved, but its approval letter could not be
                  generated. Retry generation from the reservation details page.
                </p>
              )}
              {submitted.generated_approval_status !== 'FAILED' &&
                submitted.approval_email_status === 'NO_EMAIL' && (
                  <p role="alert" className="mx-auto mt-4 max-w-lg rounded-xl border border-status-pending/25 bg-status-pending-bg p-4 text-left text-sm leading-6 text-status-pending">
                    The approval letter was generated, but it could not be emailed because the
                    external organization has no email address on record. Add one and resend the
                    letter from the reservation details page.
                  </p>
                )}
              {submitted.generated_approval_status !== 'FAILED' &&
                submitted.approval_email_status === 'FAILED' && (
                  <p role="alert" className="mx-auto mt-4 max-w-lg rounded-xl border border-status-rejected/25 bg-status-rejected-bg p-4 text-left text-sm leading-6 text-status-rejected">
                    The approval letter could not be emailed. You can retry sending it from the
                    reservation details page.
                  </p>
                )}
            </>
          )}
          {publicFlow &&
            submitted.requester_type !== 'EXTERNAL' &&
            submitted.approval_document_status === 'AWAITING' && (
              <p role="status" className="mx-auto mt-4 max-w-lg rounded-xl border border-slate-200 bg-soft/60 p-4 text-left text-sm leading-6 text-body">
                Your signed event approval letter is optional and can be uploaded whenever it becomes
                available. Your reservation is already in the GSU review queue — the letter does not
                delay review. Add it from the{' '}
                <Link
                  to={`/track-reservation?reservation_id=${encodeURIComponent(submitted.reservation_id)}`}
                  className="font-semibold underline underline-offset-2"
                >
                  reservation tracking page
                </Link>{' '}
                later.
              </p>
            )}
          {submitted.requester_type === 'CAMPUS' && (
            <p role="status" className="mx-auto mt-4 max-w-lg rounded-xl border border-status-available/25 bg-status-available-bg p-4 text-left text-sm leading-6 text-status-available">
              Internal Reservation — No Payment Required. Your final payable amount is PHP 0.00.
            </p>
          )}

          <dl className="mt-6 divide-y divide-line rounded-xl border border-line bg-soft/60 px-5 text-left">
            <ConfirmationRow label="Reservation ID" value={submitted.reservation_id} />
            <ConfirmationRow label="Facility" value={submitted.facility} />
            <ConfirmationRow
              label="Date"
              value={format(new Date(`${submitted.date}T00:00:00`), 'MMMM d, yyyy')}
            />
            <ConfirmationRow
              label="Time"
              value={`${formatTime(submitted.start_time)} – ${formatTime(submitted.end_time)}`}
            />
            <ConfirmationRow label="Event" value={submitted.event_name} />
            <ConfirmationRow label="Requester" value={submitted.requester} />
          </dl>

          <div className="mt-7 flex flex-col gap-2.5 sm:flex-row sm:justify-center">
            {!publicFlow && <Button onClick={() => navigate(`/reservations/${submitted.id}`)}>View reservation</Button>}
            <Button variant="outline" onClick={() => navigate(publicFlow ? '/' : '/reservations')}>
              {publicFlow ? 'Return to GSU Reserve' : 'Back to reservations'}
            </Button>
          </div>
        </Card>
      </div>
    )
  }

  // Equipment that is NOT already listed as a suggestion — rendered by the
  // "Add other equipment" picker so nothing appears twice on the step.
  if (editOTP) {
    const secondsLeft = Math.max(0, Math.ceil((Date.parse(editOTP.expiresAt) - editOTPNow) / 1000))
    const resendSeconds = Math.max(
      0,
      Math.ceil((Date.parse(editOTP.resendAvailableAt) - editOTPNow) / 1000),
    )
    const countdown = `${String(Math.floor(secondsLeft / 60)).padStart(2, '0')}:${String(secondsLeft % 60).padStart(2, '0')}`

    return (
      <div className="mx-auto max-w-lg pb-[calc(5rem_+_env(safe-area-inset-bottom))] lg:pb-0">
        <Card className="p-6 sm:p-8">
          {editOTPSuccess ? (
            <div role="status" className="text-center">
              <CheckCircle2 className="mx-auto size-10 text-status-available" aria-hidden />
              <h1 className="mt-4 text-xl font-semibold text-ink">Reservation updated</h1>
              <p className="mt-2 text-sm text-body">
                Your changes were verified and returned to the GSU review queue.
              </p>
            </div>
          ) : (
            <>
              <h1 className="text-xl font-semibold text-ink">Verify your changes</h1>
              <p className="mt-2 text-sm leading-6 text-body">
                Enter the six-digit code sent to {editOTP.emailHint || 'the email on your reservation'}.
                Your reservation will not change until the code is verified.
              </p>
              <Field label="Six-digit verification code" className="mt-6">
                <Input
                  autoComplete="one-time-code"
                  inputMode="numeric"
                  pattern="[0-9]*"
                  maxLength={6}
                  value={editOTPCode}
                  onChange={(event) => setEditOTPCode(event.target.value.replace(/\D/g, '').slice(0, 6))}
                  placeholder="000000"
                  className={`${reservationControlClass} text-center font-mono text-xl tracking-[0.45em]`}
                  disabled={editOTPLoading || secondsLeft === 0}
                />
              </Field>
              <p className="mt-2 text-xs text-muted" role="timer">
                {secondsLeft > 0 ? `Code expires in ${countdown}.` : 'This code has expired.'}
              </p>
              {editOTPError && (
                <p role="alert" className="mt-3 rounded-lg bg-status-rejected-bg px-3 py-2 text-sm text-status-rejected">
                  {editOTPError}
                </p>
              )}
              <div className="mt-6 flex flex-col-reverse gap-2 sm:flex-row sm:justify-between">
                <Button
                  variant="outline"
                  onClick={() => {
                    setEditOTP(null)
                    setEditOTPCode('')
                    setEditOTPError('')
                  }}
                  disabled={editOTPLoading}
                >
                  Back to changes
                </Button>
                <div className="flex flex-col gap-2 sm:flex-row">
                  <Button
                    variant="outline"
                    onClick={() => void resendEditCode()}
                    disabled={editOTPLoading || resendSeconds > 0}
                  >
                    {resendSeconds > 0 ? `Resend in ${resendSeconds}s` : 'Resend code'}
                  </Button>
                  <Button
                    onClick={() => void verifyEditCode()}
                    loading={editOTPLoading}
                    disabled={editOTPLoading || secondsLeft === 0 || editOTPCode.length !== 6}
                  >
                    Verify and save
                  </Button>
                </div>
              </div>
            </>
          )}
        </Card>
      </div>
    )
  }

  return (
    <div className="mx-auto w-full max-w-5xl pb-[calc(5rem_+_env(safe-area-inset-bottom))] lg:pb-0">
      <Link
        to={publicEditReference
          ? `/track-reservation?reservation_id=${encodeURIComponent(publicEditReference)}`
          : isEditing && editingId != null ? `/reservations/${editingId}` : publicFlow ? '/reserve' : '/reservations'}
        className="inline-flex items-center gap-1.5 text-sm font-medium text-body transition-colors hover:text-ink"
      >
        <ArrowLeft className="size-4" />
        {publicEditReference ? 'Back to tracking' : publicFlow ? 'Change organization type' : isEditing ? 'Back to reservation' : 'Back to reservations'}
      </Link>

      <div className="mt-5">
        <h1 className="text-2xl font-semibold tracking-tight text-slate-900 sm:text-[30px]">
          {isEditing
            ? 'Edit reservation'
            : isRebook
              ? isStaff
                ? 'Rebook reservation'
                : 'Request new schedule'
              : publicFlow ? 'Create a reservation' : 'New reservation'}
        </h1>
        <p className="mt-1.5 text-[15px] text-body">
          {isEditing
            ? isStaff && !publicEditReference
              ? 'Adjust the details below and save. Changes are validated and returned to the GSU review queue.'
              : 'Adjust the details below. We will email you a code and apply the changes after verification; the reservation remains subject to GSU review.'
            : isRebook
              ? 'This creates a new reservation that still needs approval. Choose a new date and time — the expired reservation is kept unchanged for history.'
              : 'Reserve a facility and the resources you need for your event.'}
        </p>
      </div>

      {/* The administrator's outstanding change request — what the requester
          is expected to fix before resubmitting. Preserved in the timeline;
          shown here so the correction is unmistakable. */}
      {isEditing && changeRequest && (
        <div className="mt-6 flex items-start gap-2.5 rounded-xl border border-status-pending/25 bg-status-pending-bg px-4 py-3.5">
          <MessageSquareWarning
            className="mt-0.5 size-4.5 shrink-0 text-status-pending"
            aria-hidden
          />
          <div>
            <p className="font-semibold text-status-pending">
              Administrator requested changes
            </p>
            <p className="mt-0.5 text-sm leading-relaxed text-status-pending">
              “{changeRequest.message}”
            </p>
            <p className="mt-1 text-xs text-status-pending/80">
              {changeRequest.by} · {formatDateTime(changeRequest.at)}
            </p>
          </div>
        </div>
      )}

      {!isEditing && !canCreateReservations && (
        <div className="mt-6">
          {user?.organization_verification_status ? (
            <OrganizationStatusNotice
              status={user.organization_verification_status}
              organization={user.organization_ref}
            />
          ) : (
            <p
              role="alert"
              className="rounded-xl border border-status-pending/25 bg-status-pending-bg px-3.5 py-2.5 text-sm text-status-pending"
            >
              {user?.reservation_block_reason}{' '}
              <Link to="/onboarding/affiliation" className="font-medium underline">
                Complete your organization registration
              </Link>
            </p>
          )}
        </div>
      )}

      <div className="mt-6 rounded-xl border border-slate-200 bg-white px-4 py-4 sm:px-5">
        <Stepper
          steps={steps}
          current={step}
          onStepClick={(index) => {
            // Allow going back to any completed step; moving forward is only
            // ever done through Continue so each step is validated in order.
            if (index < step) {
              setStepError(null)
              setStep(index)
            }
          }}
        />
      </div>

      <div className="mt-6">
        {stepKey === 'requester' && publicFlow && (
          <PublicOrganizationStep
            requesterType={requesterType}
            organization={external.organization}
            organizationId={internalOrganizationId}
            onOrganizationId={setInternalOrganizationId}
            organizationType={external.organization_type}
            email={external.contact_email}
            onChange={(key, value) => setExternal((current) => ({ ...current, [key]: value }))}
            bookerPhone={contact.phone}
            onReturningDetails={(details, token) => {
              setBookerSession(token)
              if (requesterType === 'CAMPUS' && details.organization_id != null) {
                setInternalOrganizationId(String(details.organization_id))
              }
              setExternal((current) => ({
                ...current,
                organization: details.organization_name || current.organization,
                ...(requesterType === 'EXTERNAL'
                  ? {
                      organization_type: details.organization_type || current.organization_type,
                      contact_person: details.contact_person || current.contact_person,
                    }
                  : {}),
                contact_email: details.contact_email || current.contact_email,
              }))
              setContact((current) => ({
                ...current,
                name: details.contact_person || current.name,
                phone: details.contact_phone || current.phone,
              }))
            }}
            showErrors={stepError != null}
          />
        )}

        {stepKey === 'requester' && isAdmin && (
          <AdminOrganizationRequesterStep
            requesterType={requesterType}
            onRequesterType={(type) => {
              setRequesterType(type)
              setAdminOrganization(null)
              setAdminOrganizationId('')
              setAdminOrganizationIsNew(false)
              setOrganizationSearch('')
              setExternal(EMPTY_EXTERNAL)
              setStepError(null)
            }}
            selectedOrganizationId={adminOrganizationId}
            onSelectOrganization={(organization) => {
              setAdminOrganization(organization)
              setAdminOrganizationId(String(organization.id))
              setAdminOrganizationIsNew(false)
              if (organization.organization_type !== 'INTERNAL') {
                setExternal({
                  organization: organization.organization_name,
                  organization_type: reservationOrganizationType(organization.organization_type),
                  contact_person: organization.contact_person ?? '',
                  contact_email: organization.contact_email ?? '',
                })
              } else {
                // Internal organization: pre-fill the recipient from its
                // configured email. The field stays editable so the admin can
                // override it for this reservation without changing the
                // organization record.
                setExternal({
                  ...EMPTY_EXTERNAL,
                  organization: organization.organization_name,
                  contact_email: organization.contact_email ?? '',
                })
              }
            }}
            pendingNewOrganizationName={
              adminOrganizationIsNew ? adminOrganization?.organization_name ?? '' : ''
            }
            onCreateOrganization={(organization) => {
              setAdminOrganization(organization)
              setAdminOrganizationId('')
              setAdminOrganizationIsNew(true)
              setExternal({
                organization: organization.organization_name,
                organization_type: reservationOrganizationType(organization.organization_type),
                contact_person: organization.contact_person ?? '',
                contact_email: organization.contact_email ?? '',
              })
              setStepError(null)
            }}
            search={organizationSearch}
            onSearch={setOrganizationSearch}
            showErrors={stepError != null}
          />
        )}

        {stepKey === 'requester' && isAdmin && adminInternalOrganization && (() => {
          const configuredEmail = (adminInternalOrganization.contact_email ?? '').trim()
          const missing = !configuredEmail
          const showError = (stepError != null || missing) && !adminRecipientEmailValid
          return (
            <div className="mx-auto mt-5 w-full max-w-5xl">
              <Card className="!rounded-xl !border-slate-200 !shadow-none p-5 sm:p-6">
                {missing ? (
                  <p
                    role="alert"
                    className="mb-4 flex items-start gap-2 rounded-lg border border-status-pending/25 bg-status-pending-bg px-3.5 py-2.5 text-sm text-status-pending"
                  >
                    <AlertTriangle className="mt-0.5 size-4 shrink-0" aria-hidden />
                    <span>
                      This organization does not have a configured email address. Please
                      provide an email address to receive the reservation confirmation and
                      approval documents.
                    </span>
                  </p>
                ) : (
                  <p className="mb-4 text-sm text-body">
                    The recipient below is filled from the organization&apos;s configured
                    email. You can change it for this reservation without changing the
                    organization record.
                  </p>
                )}
                <Field
                  label="Email recipient"
                  htmlFor="admin-organization-recipient-email"
                  required
                  hint="The reservation confirmation and approval documents are sent to this address."
                >
                  <Input
                    id="admin-organization-recipient-email"
                    type="email"
                    value={external.contact_email}
                    onChange={(event) =>
                      setExternal((current) => ({
                        ...current,
                        contact_email: event.target.value,
                      }))
                    }
                    maxLength={254}
                    autoComplete="email"
                    className={cn(
                      reservationControlClass,
                      showError && reservationInvalidControlClass,
                    )}
                    required
                    aria-invalid={showError}
                  />
                </Field>
                {showError && (
                  <p role="alert" className="mt-2 text-xs text-status-rejected">
                    {adminRecipientEmailMissing
                      ? 'Enter an email address for this organization.'
                      : 'Enter a valid email address.'}
                  </p>
                )}
              </Card>
            </div>
          )
        })()}

        {stepKey === 'facility' && (
          <StepFacility
            facilities={facilities ?? []}
            selected={facilityId}
            onSelect={(id) => setFacilityId(id)}
          />
        )}

        {stepKey === 'schedule' && (
          <StepSchedule
            facility={facility}
            excludeReservationId={publicEditReference ? null : editingId}
            date={date}
            onDateChange={setDate}
            startTime={startTime}
            endTime={endTime}
            onStartTime={setStartTime}
            onEndTime={setEndTime}
            report={availabilityReport}
            checking={availabilityStatus === 'CHECKING'}
            availabilityStatus={availabilityStatus}
            onUseAlternative={useAlternative}
            dateInvalid={dateInvalid}
            isCancellationRestricted={inCancellationWindow}
          />
        )}

        {stepKey === 'details' && (
          <DetailsStep
            details={details}
            onDetailsChange={setDetails}
            contact={contact}
            onContactChange={setContact}
            reservingAs={reservingAs}
            publicReservation={publicFlow}
            capacity={facility?.capacity ?? 0}
            facilityName={facility?.name ?? ''}
            suggestions={suggestions}
            suggestionsLoading={suggestionsLoading}
            suggestionsError={suggestionsError}
            suggestionsMissingDetails={suggestionsMissingDetails}
            items={items}
            onQuantity={setQuantity}
            onToggleSuggestion={addSuggestion}
            onIgnoreSuggestion={ignoreSuggestion}
            equipment={equipment}
            recommendedIds={recommendedIds}
            operatorConfig={operatorConfig}
            operatorSelections={operatorSelections}
            onOperatorChange={toggleOperator}
            resourcesLoading={resourcesLoading}
            resourcesError={resourcesError}
            resourceAvailabilityAdjusted={resourceAvailabilityAdjusted}
            scheduleComplete={scheduleComplete}
            focusAttempt={focusAttempt}
            showAllErrors={stepError != null}
            approvalLetterFile={approvalLetterFile}
            onApprovalLetterFile={setApprovalLetterFile}
            showApprovalLetter={showApprovalLetter}
          />
        )}

        {stepKey === 'review' && (
          <StepReview
            facilityName={facility?.name ?? ''}
            facilityType={facility?.facility_type ?? ''}
            dateISO={dateISO}
            startTime={startTime}
            endTime={endTime}
            details={details}
            contact={contact}
            reservingAs={reservingAs}
            participants={participants}
            equipment={equipment}
            items={items}
            report={availabilityReport}
            checking={availabilityStatus === 'CHECKING'}
            onUseAlternative={useAlternative}
            isAdmin={isAdmin}
            isCancellationRestricted={inCancellationWindow}
            pricing={availabilityReport?.pricing ?? null}
            onEditStep={(key) => goToStep(key)}
            requesterSection={
              isAdmin ? (
                <Card>
                  <CardHeader
                    title="Requester"
                    description="Who this reservation is for — separate from who created it"
                  />
                  <div className="mt-4 flex items-center gap-3">
                    <span className="flex size-10 shrink-0 items-center justify-center rounded-full bg-brand-soft text-sm font-semibold text-brand">
                      {(adminOrganization?.acronym || adminOrganization?.organization_name || '?')
                        .slice(0, 2)
                        .toUpperCase()}
                    </span>
                    <div className="min-w-0">
                      <p className="text-sm font-semibold text-ink">
                        {adminOrganization?.organization_name}
                      </p>
                      <p className="text-xs text-muted">
                        {adminOrganization?.organization_type === 'INTERNAL'
                          ? 'Internal Organization'
                          : `External Organization · ${adminOrganization?.organization_type_label || ''}`}
                      </p>
                      {adminOrganization?.organization_type === 'INTERNAL' &&
                        external.contact_email.trim() && (
                          <p className="mt-0.5 break-all text-xs text-muted">
                            Confirmation email: {external.contact_email.trim()}
                          </p>
                        )}
                    </div>
                  </div>
                </Card>
              ) : undefined
            }
          />
        )}
      </div>

      {!isEditing && isAdmin && requesterType === 'EXTERNAL' && (stepKey === 'details' || stepKey === 'review') && (
        <div className="mt-6 flex items-start gap-2.5 rounded-xl border border-brand/20 bg-brand-soft/50 px-4 py-3 text-sm text-brand">
          <CheckCircle2 className="mt-0.5 size-4 shrink-0" aria-hidden />
          <p>
            <span className="font-semibold">Administrator reservation.</span>{' '}
            External-organization reservations created by administrators are automatically
            approved, and the approval letter is emailed to the organization.
          </p>
        </div>
      )}

      {/* Fixed on mobile; the spacer on the wizard root keeps the final fields
          scrollable above it. Desktop keeps the original sticky footer layout. */}
      <div
        ref={wizardActionBarRef}
        className={cn(
          'fixed inset-x-0 z-20 mt-0 border-t border-slate-200 bg-white px-4 py-3.5 sm:px-6 lg:sticky lg:inset-x-auto lg:z-10 lg:mt-6 lg:bottom-0 lg:-mx-10 lg:px-10',
          publicFlow
            ? 'bottom-[calc(env(safe-area-inset-bottom)_+_var(--wizard-keyboard-inset,0px))]'
            : 'bottom-[calc(4rem_+_env(safe-area-inset-bottom)_+_var(--wizard-keyboard-inset,0px))]',
        )}
      >
        <div className="mx-auto flex w-full max-w-5xl flex-col gap-3">
          {!online && (
            <p
              role="status"
              className="flex items-start gap-2 rounded-lg border border-status-pending/25 bg-status-pending-bg px-3.5 py-2.5 text-sm text-body"
            >
              <WifiOff className="mt-0.5 size-4 shrink-0" aria-hidden />
              <span>
                You&apos;re offline. Availability cannot be checked, so a new request can only
                be saved on this device and synchronized later — it is not an approved
                reservation and does not hold the slot.
              </span>
            </p>
          )}
          {stepError && (
            <p
              role="alert"
              className="rounded-lg border border-status-pending/25 bg-status-pending-bg px-3.5 py-2.5 text-sm text-status-pending"
            >
              {stepError}
            </p>
          )}
          <div className="flex items-center justify-between gap-3">
            <Button
              variant="outline"
              className="min-h-11 min-w-28"
              onClick={goBack}
              disabled={createReservation.isPending || editOTPLoading}
            >
              <ArrowLeft className="size-4" /> Back
            </Button>
            {step < steps.length - 1 ? (
              <div className="flex flex-col items-end gap-1">
                <Button
                  className="min-h-11 min-w-32"
                  onClick={goNext}
                  disabled={!canContinue}
                  title={continueBlockedReason}
                  aria-describedby="continue-reason"
                >
                  Continue <ArrowRight className="size-4" />
                </Button>
                {continueBlockedReason && (
                  <p id="continue-reason" className="max-w-xs text-right text-xs text-muted">
                    {continueBlockedReason}
                  </p>
                )}
              </div>
            ) : (
              <Button
                className="min-h-11 min-w-36"
                onClick={submit}
                loading={createReservation.isPending || editOTPLoading}
                disabled={
                  (canSubmit === false && !canQueueOffline) ||
                  (!online && !canQueueOffline) ||
                  createReservation.isPending ||
                  editOTPLoading
                }
                title={
                  !online
                    ? canQueueOffline
                      ? "You're offline — this request will be saved on this device and synchronized later."
                      : "You're offline — availability must be checked online before this request can be saved."
                    : !canProceed
                      ? user?.reservation_block_reason
                      : !availabilityOk
                        ? availabilityMessage
                        : undefined
                }
              >
                {isEditing
                  ? 'Save changes'
                  : !online && canQueueOffline
                    ? 'Save for later'
                    : isAdmin
                      ? 'Create approved reservation'
                      : 'Submit reservation'}{' '}
                <ArrowRight className="size-4" />
              </Button>
            )}
          </div>
        </div>
      </div>
    </div>
  )
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

/**
 * First human-readable message from a DRF validation error body
 * ({"field": ["message", …]}), falling back to the ApiError detail or the
 * given default. Keeps backend validation visible to the requester even when
 * it is not the availability conflict the wizard handles specially.
 */
function validationMessage(error: unknown, fallback: string): string {
  if (error instanceof ApiError && error.data && typeof error.data === 'object') {
    for (const value of Object.values(error.data as Record<string, unknown>)) {
      if (typeof value === 'string' && value.trim()) return value
      if (Array.isArray(value) && typeof value[0] === 'string' && value[0].trim()) {
        return value[0]
      }
    }
    if (error.message) return error.message
  }
  return fallback
}

function PublicOrganizationStep({
  requesterType,
  organization,
  organizationId,
  onOrganizationId,
  organizationType,
  email,
  onChange,
  bookerPhone,
  onReturningDetails,
  showErrors,
}: {
  requesterType: 'CAMPUS' | 'EXTERNAL'
  organization: string
  organizationId: string
  onOrganizationId: (id: string) => void
  organizationType: string
  email: string
  onChange: (key: 'organization' | 'organization_type' | 'contact_email', value: string) => void
  bookerPhone: string
  onReturningDetails: (details: BookerLookupDetails, bookerSession: string) => void
  showErrors: boolean
}) {
  return (
    <section aria-label="Organization information" className="mx-auto w-full max-w-5xl">
      <h2 className="text-lg font-semibold text-ink">
        {requesterType === 'EXTERNAL' ? 'External organization details' : 'Internal organization details'}
      </h2>
      <p className="mt-1 text-sm text-body">
        {requesterType === 'EXTERNAL'
          ? 'Search for your organization or enter its name, then add a contact email. No account or separate registration is needed.'
          : 'Select your college, office, or unit and add a contact email for this reservation request.'}
      </p>
      <ReturningBookerLookup
        requesterType={requesterType}
        defaultPhone={bookerPhone}
        onApply={onReturningDetails}
      />
      <Card className="mt-5 !rounded-xl !border-slate-200 !shadow-none grid gap-5 p-5 sm:grid-cols-2 sm:p-6">
        {requesterType === 'EXTERNAL' ? (
          <ExternalOrganizationInput
            organization={organization}
            onChange={onChange}
            showErrors={showErrors}
          />
        ) : (
          <InternalOrganizationSelect
            organizationId={organizationId}
            onOrganizationId={onOrganizationId}
            onChange={onChange}
            showErrors={showErrors}
          />
        )}
        {requesterType === 'EXTERNAL' && (
          <Field label="Organization type" htmlFor="public-organization-type">
            <Select
              id="public-organization-type"
              value={organizationType}
              onChange={(event) => onChange('organization_type', event.target.value)}
              className={reservationControlClass}
              required
            >
              {ORGANIZATION_TYPE_OPTIONS.map(([value, label]) => (
                <option key={value} value={value}>{label}</option>
              ))}
            </Select>
          </Field>
        )}
        <Field label="Contact email" htmlFor="public-contact-email" hint="We’ll use this to send reservation updates." className="sm:col-span-2">
          <Input
            id="public-contact-email"
            type="email"
            value={email}
            onChange={(event) => onChange('contact_email', event.target.value)}
            maxLength={254}
            autoComplete="email"
            className={cn(
              reservationControlClass,
              showErrors && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email.trim()) && reservationInvalidControlClass,
            )}
            required
            aria-invalid={showErrors && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email.trim())}
          />
        </Field>
      </Card>
    </section>
  )
}

/**
 * Searchable external-organization input.
 *
 * Suggests existing registry records as the requester types (identity fields
 * only, never contacts or member data). Selecting a suggestion fills in the
 * organization's official name and type. When nothing matches, the typed name
 * is kept and the backend creates the record together with the reservation —
 * the requester never needs an account or a separate registration step.
 */
function ExternalOrganizationInput({
  organization,
  onChange,
  showErrors,
}: {
  organization: string
  onChange: (key: 'organization' | 'organization_type' | 'contact_email', value: string) => void
  showErrors: boolean
}) {
  const [open, setOpen] = useState(false)
  const term = organization.trim()
  const { data, isFetching } = usePublicOrganizations(organization)
  const options = data ?? []
  const showMatches = open && term.length >= 2

  return (
    <Field
      label="External Organization Name"
      htmlFor="public-organization"
      hint="Start typing to reuse an existing organization. If yours is not listed, keep the name you entered — it will be saved with your reservation."
      className="sm:col-span-2"
    >
      <div className="relative">
        <Search
          className="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted"
          aria-hidden
        />
        <Input
          id="public-organization"
          value={organization}
          onChange={(event) => {
            onChange('organization', event.target.value)
            setOpen(true)
          }}
          onFocus={() => setOpen(true)}
          onBlur={() => window.setTimeout(() => setOpen(false), 120)}
          placeholder="Search or enter organization name"
          maxLength={120}
          autoComplete="off"
          role="combobox"
          aria-expanded={showMatches}
          aria-controls="public-organization-options"
          aria-autocomplete="list"
          required
          className={cn(
            reservationControlClass,
            'pl-9',
            showErrors && !organization.trim() && reservationInvalidControlClass,
          )}
          aria-invalid={showErrors && !organization.trim()}
        />
        {showMatches && (
          <div
            id="public-organization-options"
            role="listbox"
            aria-label="Matching organizations"
            className="absolute left-0 right-0 z-30 mt-1 max-h-64 overflow-y-auto rounded-md border border-slate-200 bg-white py-1 shadow-lg"
          >
            {isFetching && options.length === 0 ? (
              <p className="px-3 py-2 text-sm text-muted" role="status">
                Searching organizations…
              </p>
            ) : options.length === 0 ? (
              <p className="px-3 py-2 text-sm text-muted">
                No existing organization matches “{term}”. It will be created when you submit.
              </p>
            ) : (
              options.map((option) => (
                <button
                  key={option.id}
                  type="button"
                  role="option"
                  onMouseDown={(event) => event.preventDefault()}
                  onClick={() => {
                    onChange('organization', option.organization_name)
                    onChange(
                      'organization_type',
                      reservationOrganizationType(option.organization_type),
                    )
                    setOpen(false)
                  }}
                  className="flex w-full items-center gap-3 px-3 py-2 text-left transition-colors hover:bg-soft"
                >
                  <span className="flex size-8 shrink-0 items-center justify-center rounded-lg bg-brand-soft text-brand">
                    <Building2 className="size-4" aria-hidden />
                  </span>
                  <span className="min-w-0 flex-1">
                    <span className="block truncate text-sm font-medium text-ink">
                      {option.organization_name}
                    </span>
                    <span className="block truncate text-xs text-muted">
                      {option.organization_type_label} · {option.organization_code}
                    </span>
                  </span>
                </button>
              ))
            )}
          </div>
        )}
      </div>
    </Field>
  )
}

/**
 * Returning-booker lookup.
 *
 * The phone number only identifies a previous successful reservation; saved
 * details are withheld until the email on file confirms the one-time code.
 * The first-time workflow stays available: the requester can simply skip this
 * panel or keep editing the autofilled fields.
 */
function ReturningBookerLookup({
  requesterType,
  defaultPhone,
  onApply,
}: {
  requesterType: 'CAMPUS' | 'EXTERNAL'
  defaultPhone: string
  onApply: (details: BookerLookupDetails, bookerSession: string) => void
}) {
  const [phone, setPhone] = useState(defaultPhone)
  const [session, setSession] = useState<{
    session: string
    emailHint: string
    expiresAt: string
    resendAvailableAt: string
  } | null>(null)
  const [code, setCode] = useState('')
  const [error, setError] = useState('')
  const [notice, setNotice] = useState('')
  const [applied, setApplied] = useState(false)
  const [busy, setBusy] = useState<'lookup' | 'verify' | 'resend' | null>(null)
  const [verifiedDetails, setVerifiedDetails] = useState<BookerLookupDetails | null>(null)

  useEffect(() => {
    // Prefill from the contact row once the requester fills it in elsewhere.
    setPhone((current) => current || defaultPhone)
  }, [defaultPhone])

  async function startLookup() {
    setError('')
    setNotice('')
    setApplied(false)
    setVerifiedDetails(null)
    setBusy('lookup')
    try {
      const response = await api.bookerLookup(phone.trim(), requesterType)
      setSession({
        session: response.verification_session,
        emailHint: response.email_hint,
        expiresAt: response.expires_at,
        resendAvailableAt: response.resend_available_at,
      })
      setCode('')
      setNotice(`Verification code sent to ${response.email_hint}.`)
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Unable to start the lookup.')
    } finally {
      setBusy(null)
    }
  }

  async function verify() {
    if (!session) return
    setError('')
    setBusy('verify')
    try {
      const response = await api.bookerVerify(session.session, code.trim())
      setVerifiedDetails(response.details)
      onApply(response.details, response.booker_session)
      setApplied(true)
      setSession(null)
      setCode('')
      setNotice('Saved details filled in. You can edit any field below.')
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Unable to verify the code.')
    } finally {
      setBusy(null)
    }
  }

  async function resend() {
    if (!session) return
    setError('')
    setBusy('resend')
    try {
      const response = await api.bookerResend(session.session)
      setSession((current) =>
        current
          ? {
              ...current,
              expiresAt: response.expires_at,
              resendAvailableAt: response.resend_available_at,
            }
          : current,
      )
      setNotice(`A new code was sent to ${session.emailHint}.`)
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Unable to resend the code.')
    } finally {
      setBusy(null)
    }
  }

  return (
    <>
      <Card className="mt-5 !rounded-xl !border-slate-200 !shadow-none p-5 sm:p-6">
        <h3 className="text-sm font-semibold text-ink">Returning booker?</h3>
        <p className="mt-1 text-xs leading-relaxed text-muted">
          Enter the mobile number from a previous reservation. We will email a
          verification code to the address on file before showing your saved
          organization and representative details.
        </p>
        <div className="mt-3 flex flex-col gap-2 sm:flex-row">
          <Input
            aria-label="Mobile number for returning booker lookup"
            value={phone}
            onChange={(event) => setPhone(event.target.value)}
            placeholder="09XX XXX XXXX"
            inputMode="tel"
            autoComplete="tel"
            className={cn(reservationControlClass, 'sm:max-w-xs')}
          />
          <Button
            type="button"
            variant="outline"
            loading={busy === 'lookup'}
            disabled={busy !== null || !phone.trim()}
            onClick={startLookup}
          >
            Find my details
          </Button>
        </div>

        {session && (
          <div className="mt-3 rounded-lg border border-line p-3">
            <div className="flex flex-col gap-2 sm:flex-row sm:items-center">
              <Input
                aria-label="Returning booker verification code"
                value={code}
                onChange={(event) => setCode(event.target.value)}
                placeholder="6-digit code"
                inputMode="numeric"
                maxLength={6}
                autoComplete="one-time-code"
                className={cn(reservationControlClass, 'sm:max-w-40')}
              />
              <Button
                type="button"
                loading={busy === 'verify'}
                disabled={busy !== null || code.trim().length !== 6}
                onClick={verify}
              >
                Verify
              </Button>
              <Button
                type="button"
                variant="outline"
                loading={busy === 'resend'}
                disabled={busy !== null}
                onClick={resend}
              >
                Resend
              </Button>
            </div>
            <p className="mt-2 text-xs text-muted">
              Code sent to {session.emailHint}. Do not share it with anyone.
            </p>
          </div>
        )}

        {notice && (
          <p role="status" className="mt-3 text-xs text-status-approved">
            {notice}
          </p>
        )}
        {applied && (
          <p className="mt-1 text-xs text-muted">
            The populated organization and representative fields below remain
            editable. Any changes are saved when the reservation is submitted.
          </p>
        )}
        {error && (
          <p role="alert" className="mt-3 text-sm text-status-rejected">
            {error}
          </p>
        )}
      </Card>

      {verifiedDetails && <ReservationOverview details={verifiedDetails} />}
    </>
  )
}

/**
 * Registered, active internal organizations, loaded from the existing
 * /api/auth/internal-organizations/ endpoint. Rendered only for the internal
 * flow, so the external reservation workflow never triggers this fetch.
 */
function InternalOrganizationSelect({
  organizationId,
  onOrganizationId,
  onChange,
  showErrors,
}: {
  organizationId: string
  onOrganizationId: (id: string) => void
  onChange: (key: 'organization' | 'organization_type' | 'contact_email', value: string) => void
  showErrors: boolean
}) {
  const {
    data: internalOrganizations,
    isLoading,
    isError,
  } = useInternalOrganizations()
  return (
    <>
      <Field
        label="College, office, or unit"
        htmlFor="public-organization"
        error={
          showErrors && !organizationId
            ? 'Select your college, office, or unit.'
            : undefined
        }
      >
        <Select
          id="public-organization"
          value={organizationId}
          onChange={(event) => {
            const id = event.target.value
            const selected = (internalOrganizations ?? []).find(
              (item) => String(item.id) === id,
            )
            onOrganizationId(id)
            onChange('organization', selected?.organization_name ?? '')
          }}
          required
          className={cn(reservationControlClass, showErrors && !organizationId && reservationInvalidControlClass)}
          disabled={isLoading || isError}
          aria-invalid={showErrors && !organizationId}
        >
          <option value="">
            {isLoading
              ? 'Loading organizations…'
              : isError
                ? 'Could not load organizations'
                : 'Select your college, office, or unit'}
          </option>
          {(internalOrganizations ?? []).map((item) => (
            <option key={item.id} value={item.id}>
              {item.organization_name}
            </option>
          ))}
        </Select>
      </Field>
      {isError && (
        <p role="alert" className="text-sm text-status-rejected sm:col-span-2">
          We couldn&apos;t load the list of colleges, offices, and units. Check your
          connection and try again.
        </p>
      )}
    </>
  )
}

// ---------------------------------------------------------------------------
// Requester step (administrators only)
// ---------------------------------------------------------------------------

const ORGANIZATION_TYPE_OPTIONS: [string, string][] = [
  ['SCHOOL', 'School'],
  ['GOVERNMENT', 'Government Organization'],
  ['PRIVATE', 'Private Organization'],
  ['COMMUNITY', 'Community Organization'],
  ['NGO', 'Non-Governmental Organization'],
  ['SPORTS', 'Sports Organization'],
  ['COMPANY', 'Company'],
  ['INDIVIDUAL', 'Individual'],
  ['OTHER', 'Other'],
]

type AdminOrganization = Organization | InternalOrganization

function reservationOrganizationType(type: string): string {
  switch (type) {
    case 'GOVERNMENT_AGENCY': return 'GOVERNMENT'
    case 'NGO': return 'NGO'
    case 'PRIVATE_ORGANIZATION': return 'PRIVATE'
    case 'COMMUNITY_ORGANIZATION': return 'COMMUNITY'
    case 'SCHOOL_UNIVERSITY': return 'SCHOOL'
    default: return 'OTHER'
  }
}

const EXTERNAL_ORGANIZATION_TYPE_OPTIONS: { value: ExternalOrganizationType; label: string }[] = [
  { value: 'SCHOOL_UNIVERSITY', label: 'School/University' },
  { value: 'GOVERNMENT_AGENCY', label: 'Government Agency' },
  { value: 'PRIVATE_ORGANIZATION', label: 'Private Organization' },
  { value: 'COMMUNITY_ORGANIZATION', label: 'Community Organization' },
  { value: 'NGO', label: 'NGO' },
  { value: 'OTHER', label: 'Other' },
]

function normalizeOrganizationName(value: string): string {
  return value.trim().replace(/\s+/g, ' ').toLowerCase()
}

export function AdminOrganizationRequesterStep({
  requesterType,
  onRequesterType,
  selectedOrganizationId,
  onSelectOrganization,
  onCreateOrganization,
  pendingNewOrganizationName,
  search,
  onSearch,
  showErrors,
}: {
  requesterType: 'CAMPUS' | 'EXTERNAL'
  onRequesterType: (type: 'CAMPUS' | 'EXTERNAL') => void
  selectedOrganizationId: string
  onSelectOrganization: (organization: AdminOrganization) => void
  /** Add a not-yet-saved external organization as the requester. */
  onCreateOrganization: (organization: Organization) => void
  /** Name of the inline-added organization still to be saved, or ''. */
  pendingNewOrganizationName: string
  search: string
  onSearch: (value: string) => void
  showErrors: boolean
}) {
  const internalQuery = useInternalOrganizations()
  // Every active external record — including the PENDING ones created by
  // public requests — is selectable here. Verification status stays visible
  // but no longer hides an organization from manual reservations.
  const externalQuery = useOrganizations(
    { search: search.trim() || undefined },
    requesterType === 'EXTERNAL',
  )
  const externalRows = Array.isArray(externalQuery.data)
    ? externalQuery.data
    : externalQuery.data?.results ?? []
  const choices: AdminOrganization[] = requesterType === 'CAMPUS'
    ? (internalQuery.data ?? []).filter((organization) => {
        const needle = search.trim().toLowerCase()
        return !needle || `${organization.organization_name} ${organization.acronym}`.toLowerCase().includes(needle)
      })
    : externalRows.filter((organization) => organization.is_active && !organization.is_internal)

  // Inline "add organization" form. Reuses an existing record when the typed
  // name matches one already in the registry; otherwise creates the record as
  // part of the reservation (the backend resolves it again on save as the
  // authoritative duplicate check).
  const [newName, setNewName] = useState('')
  const [newType, setNewType] = useState<ExternalOrganizationType>('SCHOOL_UNIVERSITY')
  const [newContactPerson, setNewContactPerson] = useState('')
  const [newContactEmail, setNewContactEmail] = useState('')
  const [newOrganizationError, setNewOrganizationError] = useState('')

  function addOrganization() {
    const name = newName.trim()
    if (!name) {
      setNewOrganizationError('Enter the organization name.')
      return
    }
    if (!newContactPerson.trim()) {
      setNewOrganizationError('Enter the contact person for this organization.')
      return
    }
    const needle = normalizeOrganizationName(name)
    const existing =
      externalRows.find(
        (organization) =>
          organization.is_active !== false &&
          !organization.is_internal &&
          normalizeOrganizationName(organization.organization_name) === needle &&
          organization.organization_type === newType,
      ) ??
      externalRows.find(
        (organization) =>
          organization.is_active !== false &&
          !organization.is_internal &&
          normalizeOrganizationName(organization.organization_name) === needle,
      )
    if (existing) {
      onSelectOrganization(existing)
    } else {
      onCreateOrganization({
        id: 0,
        organization_code: '',
        organization_name: name,
        organization_type: newType,
        organization_type_label:
          EXTERNAL_ORGANIZATION_TYPE_OPTIONS.find((option) => option.value === newType)?.label ?? '',
        verification_status: 'PENDING',
        verification_status_label: 'Pending',
        is_internal: false,
        is_active: true,
        contact_person: newContactPerson.trim(),
        contact_email: newContactEmail.trim(),
      })
    }
    setNewName('')
    setNewContactPerson('')
    setNewContactEmail('')
    setNewOrganizationError('')
  }

  return (
    <section aria-label="Who is this reservation for?" className="mx-auto w-full max-w-5xl">
      <h2 className="text-lg font-semibold text-ink">Who is this reservation for?</h2>
      <p className="mt-1 text-sm text-body">
        Select the organization requesting this reservation. You can create reservations on behalf of internal or external organizations.
      </p>

      <div className="mt-5 grid gap-3 sm:grid-cols-2">
        <button
          type="button"
          onClick={() => onRequesterType('CAMPUS')}
          aria-pressed={requesterType === 'CAMPUS'}
          className={cn(
            'rounded-lg border bg-white text-left transition-colors',
            requesterType === 'CAMPUS' ? 'border-brand ring-2 ring-brand/15' : 'border-slate-200 hover:border-slate-300',
          )}
        >
          <div className="flex items-start gap-3 p-4">
            <span className="flex size-9 shrink-0 items-center justify-center rounded-lg bg-brand-soft text-brand">
              <Building2 className="size-4.5" aria-hidden />
            </span>
            <div>
              <p className="text-sm font-semibold text-ink">Internal Organization</p>
              <p className="mt-0.5 text-[13px] text-body">
                NORSU-BSC colleges, departments, offices, and recognized campus organizations.
              </p>
            </div>
          </div>
        </button>
        <button
          type="button"
          onClick={() => onRequesterType('EXTERNAL')}
          aria-pressed={requesterType === 'EXTERNAL'}
          className={cn(
            'rounded-lg border bg-white text-left transition-colors',
            requesterType === 'EXTERNAL' ? 'border-brand ring-2 ring-brand/15' : 'border-slate-200 hover:border-slate-300',
          )}
        >
          <div className="flex items-start gap-3 p-4">
            <span className="flex size-9 shrink-0 items-center justify-center rounded-lg bg-brand-soft text-brand">
              <Building2 className="size-4.5" aria-hidden />
            </span>
            <div>
              <p className="text-sm font-semibold text-ink">External Organization</p>
              <p className="mt-0.5 text-[13px] text-body">
                Outside schools, government agencies, companies, and community organizations.
              </p>
            </div>
          </div>
        </button>
      </div>

      <Card className="mt-5 !rounded-xl !border-slate-200 !shadow-none">
        <CardHeader
          title={requesterType === 'CAMPUS' ? 'Search internal organizations' : 'Search external organizations'}
          description={requesterType === 'CAMPUS'
            ? 'Select a registered NORSU-BSC organization.'
            : 'Select an existing external organization or add a new one below.'}
        />
        <div className="relative mt-4">
          <Search className="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted" aria-hidden />
          <Input
            type="search"
            value={search}
            onChange={(event) => onSearch(event.target.value)}
            placeholder="Search organization name or acronym…"
            className={`${reservationControlClass} pl-9`}
            aria-label={requesterType === 'CAMPUS' ? 'Search internal organizations' : 'Search external organizations'}
          />
        </div>
        {((requesterType === 'CAMPUS' && internalQuery.isLoading) ||
          (requesterType === 'EXTERNAL' && externalQuery.isFetching)) && choices.length === 0 && (
          <p className="mt-3 px-1 py-2 text-sm text-muted" role="status">Loading organizations…</p>
        )}
        {((requesterType === 'CAMPUS' && internalQuery.isError) ||
          (requesterType === 'EXTERNAL' && externalQuery.isError)) && (
          <p role="alert" className="mt-3 text-sm text-status-rejected">We couldn&apos;t load organizations. Try again.</p>
        )}
        {!((requesterType === 'CAMPUS' && internalQuery.isLoading) ||
          (requesterType === 'EXTERNAL' && externalQuery.isFetching)) && choices.length === 0 && (
          <p className="mt-3 px-1 py-2 text-sm text-muted">No organizations match your search.</p>
        )}
        <div className="mt-3 max-h-72 space-y-2 overflow-y-auto">
          {choices.map((organization) => {
            const selected = String(organization.id) === selectedOrganizationId
            const internal = organization.organization_type === 'INTERNAL'
            return (
              <button
                key={organization.id}
                type="button"
                onClick={() => onSelectOrganization(organization)}
                aria-pressed={selected}
                className={cn(
                  'flex min-h-14 w-full items-center gap-3 rounded-xl border p-3 text-left transition-colors',
                  selected ? 'border-brand bg-brand-soft/40' : 'border-line hover:border-line-strong hover:bg-soft',
                )}
              >
                <span className="flex size-9 shrink-0 items-center justify-center rounded-lg bg-brand-soft text-brand">
                  <Building2 className="size-4" aria-hidden />
                </span>
                <span className="min-w-0 flex-1">
                  <span className="block truncate text-sm font-medium text-ink">
                    {internal && organization.acronym ? `${organization.acronym} · ` : ''}{organization.organization_name}
                  </span>
                  <span className="block truncate text-xs text-muted">
                    {internal
                      ? 'Internal Organization'
                      : [
                          organization.organization_type_label,
                          organization.organization_code,
                          organization.status_label,
                        ]
                          .filter(Boolean)
                          .join(' · ')}
                  </span>
                </span>
                {selected && <Badge tone="brand">Selected</Badge>}
              </button>
            )
          })}
        </div>
        {showErrors && !selectedOrganizationId && !pendingNewOrganizationName.trim() && (
          <p className="mt-3 text-xs text-status-rejected">
            Select an existing organization or add a new one to continue.
          </p>
        )}
        {requesterType === 'EXTERNAL' && pendingNewOrganizationName.trim() && (
          <p role="status" className="mt-4 rounded-lg border border-brand/20 bg-brand-soft/40 px-3.5 py-2.5 text-sm text-brand">
            <span className="font-semibold">{pendingNewOrganizationName.trim()}</span> will be
            saved as a new external organization with this reservation.
          </p>
        )}
        {requesterType === 'EXTERNAL' && (
          <div className="mt-5 rounded-xl border border-line bg-soft/60 p-4">
            <p className="text-sm font-semibold text-ink">Add a new external organization</p>
            <p className="mt-0.5 text-xs leading-relaxed text-muted">
              Not in the list? Enter it here — an existing match is reused and a new
              organization is saved with this reservation. It becomes available for
              future public and administrator reservations immediately.
            </p>
            <div className="mt-3 grid gap-3 sm:grid-cols-2">
              <Field label="External Organization Name" htmlFor="admin-new-organization">
                <Input
                  id="admin-new-organization"
                  value={newName}
                  onChange={(event) => setNewName(event.target.value)}
                  placeholder="Search or enter organization name"
                  maxLength={160}
                  autoComplete="off"
                  className={reservationControlClass}
                />
              </Field>
              <Field label="Organization type" htmlFor="admin-new-organization-type">
                <Select
                  id="admin-new-organization-type"
                  value={newType}
                  onChange={(event) => setNewType(event.target.value as ExternalOrganizationType)}
                  className={reservationControlClass}
                >
                  {EXTERNAL_ORGANIZATION_TYPE_OPTIONS.map((option) => (
                    <option key={option.value} value={option.value}>
                      {option.label}
                    </option>
                  ))}
                </Select>
              </Field>
              <Field label="Contact person" htmlFor="admin-new-organization-contact">
                <Input
                  id="admin-new-organization-contact"
                  value={newContactPerson}
                  onChange={(event) => setNewContactPerson(event.target.value)}
                  maxLength={120}
                  className={reservationControlClass}
                />
              </Field>
              <Field label="Contact email (optional)" htmlFor="admin-new-organization-email">
                <Input
                  id="admin-new-organization-email"
                  type="email"
                  value={newContactEmail}
                  onChange={(event) => setNewContactEmail(event.target.value)}
                  maxLength={254}
                  className={reservationControlClass}
                />
              </Field>
            </div>
            {newOrganizationError && (
              <p role="alert" className="mt-2 text-xs text-status-rejected">
                {newOrganizationError}
              </p>
            )}
            <div className="mt-3 flex items-center gap-3">
              <Button type="button" variant="outline" onClick={addOrganization}>
                Add and select
              </Button>
              <Link
                to="/organizations"
                className="text-xs font-medium text-brand underline underline-offset-2"
              >
                Manage organizations
              </Link>
            </div>
          </div>
        )}
      </Card>
    </section>
  )
}
