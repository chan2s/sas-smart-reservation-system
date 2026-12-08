import type {
  AdminUser,
  AdminUserCreatePayload,
  AdminUserCreateResult,
  AdminUserPasswordResult,
  AdminUserStatusResult,
  AdminUserUpdatePayload,
  Affiliation,
  AvailabilityCheck,
  BookedDateEvent,
  BookerLookupDetails,
  CalendarEvent,
  CampusUserOption,
  ChatbotResponse,
  DashboardSummary,
  Equipment,
  EquipmentCategory,
  EquipmentImage,
  EquipmentCondition,
  EquipmentHistoryItem,
  EquipmentStats,
  EquipmentStatus,
  EventType,
  Facility,
  FacilityImage,
  FacilityPayload,
  FacilityResource,
  FacilityResourcePayload,
  Insights,
  InternalOrganization,
  LoginActivity,
  MaintenanceRecord,
  MyAffiliation,
  NoShowAlert,
  NoShowAlertsResponse,
  Notification,
  Organization,
  OrganizationDuplicateGroup,
  PublicOrganizationOption,
  OrganizationReservationHistoryRow,
  Paginated,
  PricingQuote,
  PushDevice,
  PushSubscriptionPayload,
  Recommendation,
  ReportDefinition,
  ReportDetail,
  RequesterType,
  RequesterBreakdown,
  ReservationDetail,
  ReservationPaymentInfo,
  ReservationStatus,
  ReservationSummary,
  Role,
  TrendPoint,
  User,
  Utilization,
  VerificationStatus,
} from './types'

import { OfflineError, isMutationAllowed } from './offline/connectivity'

const ACCESS_KEY = 'sas_access'
const REFRESH_KEY = 'sas_refresh'

export class ApiError extends Error {
  status: number
  data: unknown

  constructor(status: number, message: string, data?: unknown) {
    super(message)
    this.status = status
    this.data = data
  }
}

/**
 * First human-readable message from an API failure.
 *
 * DRF validation errors arrive as `{"field": ["message", …]}` and carry no
 * `detail`, so the raw `message` is only "Request failed (400)". Surface the
 * backend's field message (for example "… is not a valid choice.") instead of
 * a generic fallback whenever one is available.
 */
export function apiErrorMessage(error: unknown, fallback: string): string {
  if (error instanceof ApiError) {
    const data = error.data
    if (data && typeof data === 'object') {
      const record = data as Record<string, unknown>
      const detail = record.detail
      if (typeof detail === 'string' && detail.trim()) return detail
      for (const value of Object.values(record)) {
        if (typeof value === 'string' && value.trim()) return value
        if (Array.isArray(value) && typeof value[0] === 'string' && value[0].trim()) {
          return value[0]
        }
      }
    }
    if (error.message) return error.message
  }
  // Surface transport/offline errors (OfflineError, fetch failures) instead of
  // a generic fallback, so the user understands why an action did not run.
  if (error instanceof Error && error.message) return error.message
  return fallback
}

/**
 * True when the login endpoint refused the request because the account is
 * deactivated — correct credentials, but an administrator cleared
 * `is_active` (the 403 body carries `code: "account_deactivated"`, see
 * `LoginSerializer`). Bad credentials return a generic 401 and never match,
 * so the SPA can safely show the dedicated modal for this condition alone.
 */
export function isDeactivatedAccountError(error: unknown): boolean {
  if (!(error instanceof ApiError) || error.status !== 403) return false
  const data = error.data
  return (
    !!data &&
    typeof data === 'object' &&
    (data as Record<string, unknown>).code === 'account_deactivated'
  )
}

export const tokenStore = {
  get access() {
    return localStorage.getItem(ACCESS_KEY)
  },
  get refresh() {
    return localStorage.getItem(REFRESH_KEY)
  },
  set(access: string, refresh: string) {
    localStorage.setItem(ACCESS_KEY, access)
    localStorage.setItem(REFRESH_KEY, refresh)
  },
  clear() {
    localStorage.removeItem(ACCESS_KEY)
    localStorage.removeItem(REFRESH_KEY)
  },
}

/**
 * Store tokens coming from the Google OAuth callback. The backend hands the
 * JWT pair back via a URL fragment (#access=…&refresh=…) on /auth/callback —
 * fragments are never sent to a server, so tokens stay out of logs/history.
 * This function consumes and clears the fragment immediately.
 */
export function consumeOAuthFragment(): { access: string; refresh: string } | null {
  const hash = window.location.hash.replace(/^#/, '')
  if (!hash.includes('access=')) return null
  const params = new URLSearchParams(hash)
  const access = params.get('access')
  const refresh = params.get('refresh')
  // Scrub the fragment from the address bar regardless of validity.
  history.replaceState(null, '', window.location.pathname + window.location.search)
  if (!access || !refresh) return null
  tokenStore.set(access, refresh)
  return { access, refresh }
}

let refreshPromise: Promise<boolean> | null = null

async function request<T>(
  path: string,
  options: RequestInit = {},
  retry = true,
): Promise<T> {
  const headers = new Headers(options.headers)
  if (!(options.body instanceof FormData)) {
    headers.set('Content-Type', 'application/json')
  }
  const access = tokenStore.access
  if (access) headers.set('Authorization', `Bearer ${access}`)

  // Offline safety: a write must never be attempted (and definitely never
  // queued for silent replay) while the backend is unreachable. Django stays
  // the only authority for reservations, approvals, availability and check-in.
  const method = (options.method ?? 'GET').toUpperCase()
  if (method !== 'GET' && method !== 'HEAD' && !isMutationAllowed()) {
    throw new OfflineError()
  }

  const response = await fetch(path, { ...options, headers })

  if (response.status === 401 && tokenStore.refresh && retry) {
    const refreshed = await refreshAccessToken()
    if (refreshed) return request<T>(path, options, false)
  }

  if (!response.ok) {
    let data: unknown = null
    let message = `Request failed (${response.status})`
    try {
      data = await response.json()
      const detail = (data as { detail?: string }).detail
      if (detail) message = detail
    } catch {
      /* non-JSON error body */
    }
    throw new ApiError(response.status, message, data)
  }

  if (response.status === 204) return undefined as T
  return response.json() as Promise<T>
}

async function refreshAccessToken(): Promise<boolean> {
  if (!refreshPromise) {
    refreshPromise = (async () => {
      const refresh = tokenStore.refresh
      if (!refresh) return false
      try {
        const response = await fetch('/api/auth/refresh/', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ refresh }),
        })
        if (!response.ok) {
          // Only drop the session when the token itself is invalid/expired.
          // Network blips (5xx, offline) must not log the user out.
          if ([401, 403].includes(response.status)) {
            tokenStore.clear()
            // The session is unrecoverable. Broadcast so the auth provider can
            // drop the stale user instead of leaving a "zombie" logged-in
            // session where every request fails behind a normal-looking UI.
            window.dispatchEvent(new Event('gso:auth-expired'))
          }
          return false
        }
        const data = (await response.json()) as { access: string; refresh?: string }
        localStorage.setItem(ACCESS_KEY, data.access)
        // The backend rotates refresh tokens (ROTATE_REFRESH_TOKENS=True):
        // each refresh returns a NEW refresh token and invalidates the old
        // one. Persist it, or the next 401 would try to refresh with a dead
        // token and the session would die after ~60 minutes.
        if (data.refresh) localStorage.setItem(REFRESH_KEY, data.refresh)
        return true
      } catch {
        // Network failure — keep tokens and let the request error surface.
        return false
      } finally {
        refreshPromise = null
      }
    })()
  }
  return refreshPromise
}

export const api = {
  get: <T>(path: string) => request<T>(path),
  post: <T>(path: string, body?: unknown) =>
    request<T>(path, { method: 'POST', body: body === undefined ? undefined : JSON.stringify(body) }),
  postForm: <T>(path: string, form: FormData) =>
    request<T>(path, { method: 'POST', body: form }),
  patch: <T>(path: string, body: unknown) =>
    request<T>(path, { method: 'PATCH', body: JSON.stringify(body) }),
  patchForm: <T>(path: string, form: FormData) =>
    request<T>(path, { method: 'PATCH', body: form }),
  delete: <T>(path: string) => request<T>(path, { method: 'DELETE' }),

  // Binary downloads (uploaded documents, and any future Content-Disposition
  // endpoint that must carry the Authorization header — <embed>/<iframe> and
  // plain anchors cannot).
  /** Fetch a document as a Blob and return an object URL for embed/new-tab use. */
  fileUrl: async (path: string): Promise<string> => {
    const blob = await requestBlob(path)
    return URL.createObjectURL(blob)
  },
  /** POST authenticated data and resolve the binary response as an object URL. */
  postFileUrl: async (path: string, body: unknown): Promise<string> => {
    const blob = await requestBlob(path, true, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(body),
    })
    return URL.createObjectURL(blob)
  },
  /** Download a document as an attachment with the given filename. */
  downloadFile: async (path: string, filename: string): Promise<void> => {
    const blob = await requestBlob(path)
    const url = URL.createObjectURL(blob)
    const anchor = document.createElement('a')
    anchor.href = url
    anchor.download = filename
    document.body.appendChild(anchor)
    anchor.click()
    anchor.remove()
    URL.revokeObjectURL(url)
  },

  // Auth ---------------------------------------------------------------
  /** Email/username + password sign-in: authenticates in a single step. */
  login: async (username: string, password: string) => {
    const data = await request<{ access: string; refresh: string; user: User }>(
      '/api/auth/login/',
      { method: 'POST', body: JSON.stringify({ username, password }) },
      false,
    )
    tokenStore.set(data.access, data.refresh)
    return data.user
  },
  googleConfig: () =>
    api.get<{
      configured: boolean
      client_id?: string
      authorize_url?: string
      redirect_uri?: string
      scope?: string[]
    }>('/api/auth/google/'),
  // The origin hint lets the backend bind the OAuth flow to the environment
  // the browser is actually in (localhost, 127.0.0.1, or the current Dev
  // Tunnel). The backend validates it against its allowlist, so a spoofed
  // value changes nothing. `intent` only chooses which page the callback
  // returns OAuth errors to (register vs. login) — both share one flow.
  googleStart: (frontendOrigin?: string, intent?: 'login' | 'register') => {
    const params = new URLSearchParams()
    if (frontendOrigin) params.set('frontend_origin', frontendOrigin)
    if (intent) params.set('intent', intent)
    const qs = params.toString()
    return api.get<{ authorize_url: string }>(
      `/api/auth/google/start/${qs ? `?${qs}` : ''}`,
    )
  },
  auditLog: (params: { action?: string; search?: string; page?: number } = {}) => {
    const qs = new URLSearchParams()
    if (params.action) qs.set('action', params.action)
    if (params.search) qs.set('search', params.search)
    if (params.page) qs.set('page', String(params.page))
    const suffix = qs.toString() ? `?${qs.toString()}` : ''
    return api.get<{
      count: number
      num_pages: number
      results: AuditLogEntry[]
    }>(`/api/auth/audit-log/${suffix}`)
  },
  /** Administrator user management (list / create / edit / reset / delete). */
  adminUsers: (
    params: { search?: string; role?: Role; is_active?: string; page?: number } = {},
  ) => {
    const qs = new URLSearchParams()
    if (params.search) qs.set('search', params.search)
    if (params.role) qs.set('role', params.role)
    if (params.is_active) qs.set('is_active', params.is_active)
    if (params.page) qs.set('page', String(params.page))
    const suffix = qs.toString() ? `?${qs.toString()}` : ''
    return api.get<Paginated<AdminUser>>(`/api/auth/users/${suffix}`)
  },
  createUser: (payload: AdminUserCreatePayload) =>
    api.post<AdminUserCreateResult>('/api/auth/users/', payload),
  updateUser: (id: number, payload: AdminUserUpdatePayload) =>
    api.patch<AdminUser>(`/api/auth/users/${id}/`, payload),
  /**
   * Replace an account's password. Omitting `password` asks the backend to
   * generate a one-time temporary password returned in the response.
   */
  resetUserPassword: (id: number, password?: string) =>
    api.post<AdminUserPasswordResult>(
      `/api/auth/users/${id}/password/`,
      password ? { password } : {},
    ),
  deleteUser: (id: number) => api.delete<void>(`/api/auth/users/${id}/`),
  /**
   * Activate or deactivate an account. Deactivation only clears the backend's
   * `is_active` flag — nothing is deleted and the change is reversible.
   */
  setUserStatus: (id: number, isActive: boolean) =>
    api.post<AdminUserStatusResult>(`/api/auth/users/${id}/status/`, {
      is_active: isActive,
    }),
  /** Administrator login activity (successful sign-ins, newest first). */
  loginActivity: (
    params: {
      search?: string
      user?: number
      method?: string
      date_from?: string
      date_to?: string
      page?: number
    } = {},
  ) => {
    const qs = new URLSearchParams()
    if (params.search) qs.set('search', params.search)
    if (params.user) qs.set('user', String(params.user))
    if (params.method) qs.set('method', params.method)
    if (params.date_from) qs.set('date_from', params.date_from)
    if (params.date_to) qs.set('date_to', params.date_to)
    if (params.page) qs.set('page', String(params.page))
    const suffix = qs.toString() ? `?${qs.toString()}` : ''
    return api.get<Paginated<LoginActivity>>(`/api/auth/login-activity/${suffix}`)
  },
  register: (payload: Record<string, unknown>) =>
    api.post<User>('/api/auth/register/', payload),
  // This profile contains live approval state; never reuse a cached response
  // when refreshing it after an organization verification decision.
  me: () => request<User>('/api/auth/me/', { cache: 'no-store' }),

  // Affiliation + external organizations ---------------------------------
  // The organization is never chosen from the client: the backend resolves
  // it from the authenticated profile. These calls only submit the caller's
  // own affiliation/registration details.
  myAffiliation: () => api.get<MyAffiliation>('/api/auth/affiliation/'),
  setAffiliation: (payload: AffiliationPayload) =>
    api.post<MyAffiliation>('/api/auth/affiliation/', payload),
  organizations: (params: OrganizationFilters = {}) => {
    const qs = new URLSearchParams()
    if (params.status) qs.set('status', params.status)
    if (params.type) qs.set('type', params.type)
    if (params.search) qs.set('search', params.search)
    if (params.is_active) qs.set('is_active', params.is_active)
    if (params.page) qs.set('page', String(params.page))
    const suffix = qs.toString() ? `?${qs.toString()}` : ''
    return api.get<Paginated<Organization> | Organization[]>(
      `/api/auth/organizations/${suffix}`,
    )
  },
  organization: (id: number) => api.get<Organization>(`/api/auth/organizations/${id}/`),
  updateOrganization: (id: number, payload: Partial<Organization>) =>
    api.patch<Organization>(`/api/auth/organizations/${id}/edit/`, payload),
  organizationReservations: (id: number, page = 1) =>
    api.get<Paginated<OrganizationReservationHistoryRow>>(
      `/api/auth/organizations/${id}/reservations/?page=${page}`,
    ),
  organizationDuplicates: () =>
    api.get<{ count: number; groups: OrganizationDuplicateGroup[] }>(
      '/api/auth/organizations/duplicates/',
    ),
  verifyOrganization: (id: number, action: OrganizationVerificationAction, notes = '') =>
    api.post<Organization>(`/api/auth/organizations/${id}/verify/`, { action, notes }),
  /** Returning-booker phone lookup (OTP-gated; no details before verify). */
  bookerLookup: (phone: string, requester_type: 'CAMPUS' | 'EXTERNAL' = 'EXTERNAL') =>
    api.post<BookerLookupResponse>('/api/public/reservations/booker-lookup/', {
      phone,
      requester_type,
    }),
  bookerResend: (verification_session: string) =>
    api.post<BookerLookupResponse>('/api/public/reservations/booker-resend/', {
      verification_session,
    }),
  bookerVerify: (verification_session: string, otp: string) =>
    api.post<BookerVerifyResponse>('/api/public/reservations/booker-verify/', {
      verification_session,
      otp,
    }),
  /** Seeded campus organizations for the register/affiliation pickers. */
  internalOrganizations: () =>
    api.get<InternalOrganization[]>('/api/auth/internal-organizations/'),
}

export type OrganizationVerificationAction =
  | 'approve'
  | 'reject'
  | 'suspend'
  | 'reactivate'

export interface OrganizationFilters {
  status?: VerificationStatus
  type?: string
  search?: string
  is_active?: 'true' | 'false'
  page?: number
}

export interface BookerLookupResponse {
  verification_session: string
  expires_at: string
  resend_available_at: string
  email_hint: string
  phone_hint?: string
}

export interface BookerVerifyResponse {
  booker_session: string
  expires_at: string
  details: BookerLookupDetails
}

/** Payload for POST /api/auth/affiliation/ — external registration included. */
export interface AffiliationPayload {
  affiliation: Affiliation
  /** NORSU office/department, for internal affiliations. */
  organization?: string
  /** Managed internal organization id, for internal affiliations. */
  organization_id?: number | null
  // Present only when registering an external organization.
  organization_name?: string
  organization_type?: string
  contact_person?: string
  contact_email?: string
  contact_number?: string
  address?: string
  purpose?: string
}

export interface AuditLogEntry {
  id: number
  actor_name: string
  action: string
  action_label: string
  object_type: string
  object_id: string
  object_repr: string
  detail: string
  ip_address: string | null
  created_at: string
}

export interface ReservationFilters {
  status?: ReservationStatus
  requester_type?: RequesterType
  /** Internal organization acronym/code, or "EXTERNAL" for any external requester. */
  organization?: string
  date?: string
  from?: string
  to?: string
  facility?: number
  requester?: number
  equipment?: number
  search?: string
  page?: number
  ordering?: string
}

export interface EquipmentPayload {
  name: string
  category_id: number
  description: string
  total_quantity: number
  unit: string
  condition: EquipmentCondition
  status: EquipmentStatus
  storage_location: string
  asset_code: string
  notes: string
  image?: File | string | null
}

/**
 * One gallery change set, produced by the admin image manager and applied by
 * the gallery save hooks (`useSaveEquipmentGallery`, `useSaveFacilityGallery`).
 *
 * Images are addressed either by their existing gallery id or by their index in
 * `files` (a brand-new image only receives an id once the backend stores it).
 *
 * Shared by equipment and facilities: the shape is identical for both, so the
 * same manager component and save logic serve either entity.
 */
export type GalleryImageRef = { id: number } | { fileIndex: number }

export interface GalleryChange {
  /** Every new File to upload, in the order they should appear. Real Files only. */
  files: File[]
  /** Existing gallery image ids the admin removed. */
  deleteIds: number[]
  /** Display order of every surviving image. */
  order: GalleryImageRef[]
  /** The image that should become primary, if the admin changed it. */
  primary: GalleryImageRef | null
}

/** Backward-compatible aliases for the equipment naming. */
export type EquipmentImageRef = GalleryImageRef
export type EquipmentGalleryChange = GalleryChange

export const EMPTY_GALLERY_CHANGE: GalleryChange = {
  files: [],
  deleteIds: [],
  order: [],
  primary: null,
}

export function galleryChangeIsEmpty(change: GalleryChange): boolean {
  return (
    change.files.length === 0 &&
    change.deleteIds.length === 0 &&
    change.order.length === 0 &&
    change.primary === null
  )
}

export interface CreateReservationPayload {
  facility_id: number
  date: string
  start_time: string
  end_time: string
  event_name: string
  event_type: EventType
  organization: string
  /** Selected registered organization for public internal or staff reservations. */
  organization_id?: number
  /** Single-use token from a verified returning-booker lookup. */
  booker_session?: string
  organization_type?: string
  purpose: string
  description: string
  expected_participants: number
  contact_person: string
  contact_email?: string
  /** Optional contact mobile number (PH mobile format). Null for old rows. */
  contact_phone?: string | null
  special_requirements: string
  notes: string
  items: { equipment_id: number; quantity: number; operator?: boolean }[]
  /** Legacy staff-only account requester, retained for compatibility. */
  requester_id?: number
  /** CAMPUS represents an internal organization; EXTERNAL an external organization. */
  requester_type?: RequesterType
  /** Rebook / "request new schedule": the expired reservation this one is from. */
  rebooked_from_id?: number
  /** Idempotency key; a retry returns the same reservation (never a duplicate). */
  client_request_id?: string
  /**
   * Set only by the offline queue. It tells Django the submission was captured
   * without a live availability check, so it must never be auto-approved and
   * must be revalidated against current availability.
   */
  offline_queued?: boolean
  approval_letter_image?: File
}

/**
 * Payload for an email-verified revision of a reservation awaiting review.
 * Deliberately narrower than CreateReservationPayload:
 * requester identity, organization, and status are decided by the backend and
 * never accepted from the client. Description/special-requirements are
 * intentionally omitted so untouched legacy values are preserved server-side.
 */
export interface ResubmitReservationPayload {
  facility_id: number
  date: string
  start_time: string
  end_time: string
  event_name: string
  event_type: EventType
  purpose: string
  expected_participants: number
  notes: string
  contact_person: string
  /** Optional contact mobile number; null keeps the stored (empty) value. */
  contact_phone?: string | null
  items: { equipment_id: number; quantity: number; operator?: boolean }[]
}

export interface ReservationEditOTPResponse {
  verification_session?: string
  expires_at: string
  resend_available_at: string
  email_hint?: string
}

export interface PublicReservationTracking {
  reservation_id: string
  status: string
  status_label: string
  event_name: string
  organization: string
  facility: string
  date: string
  start_time: string
  end_time: string
  created_at: string
  approval_document_status: 'NOT_REQUIRED' | 'AWAITING' | 'SUBMITTED'
  approval_document_status_label: string
  can_edit: boolean
  reschedule: PublicRescheduleState
}

export interface PublicReservationEditDetails {
  id: number
  requester_type: 'CAMPUS' | 'EXTERNAL'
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

export interface PublicReservationSubmission {
  id: number
  reservation_id: string
  status: ReservationStatus
  event_name: string
  organization: string
  facility: string
  date: string
  start_time: string
  end_time: string
  requester: string
  requester_type: 'CAMPUS' | 'EXTERNAL'
  approval_document_status: 'NOT_REQUIRED' | 'AWAITING' | 'SUBMITTED'
  approval_document_status_label: string
  /** Present on administrator-created submissions; absent on the public response. */
  generated_approval_status?: 'NOT_STARTED' | 'GENERATED' | 'FAILED'
  generated_approval_at?: string | null
  approval_email_status?: string
}

export type RescheduleRequestStatus =
  | 'PENDING'
  | 'APPROVED'
  | 'REJECTED'
  | 'INFO_REQUIRED'

/** Public reschedule state shown on the tracking page (no contact details). */
export interface PublicRescheduleRequest {
  status: RescheduleRequestStatus
  status_label: string
  requested_date: string
  requested_start_time: string
  requested_end_time: string
  reason: string
  submitted_at: string
  rejection_reason: string
  admin_message: string
}

export interface PublicRescheduleState {
  can_request: boolean
  request: PublicRescheduleRequest | null
}

/** Staff-only reschedule request attached to a reservation detail payload. */
export interface RescheduleRequest {
  id: number
  reservation: number
  reservation_reference: string
  current_date: string
  current_start_time: string
  current_end_time: string
  requested_date: string
  requested_start_time: string
  requested_end_time: string
  reason: string
  status: RescheduleRequestStatus
  status_label: string
  admin_message: string
  rejection_reason: string
  submitted_at: string
  reviewed_by_name: string
  reviewed_at: string | null
}

export interface RescheduleRequestPayload {
  requested_date: string
  requested_start_time: string
  requested_end_time: string
  reason: string
}

export const endpoints = {
  facilities: (params?: Record<string, string>) => {
    const qs = new URLSearchParams(params).toString()
    return api.get<Facility[]>(`/api/facilities/${qs ? `?${qs}` : ''}`)
  },
  publicReservationFacilities: () =>
    api.get<Facility[]>('/api/public/reservations/catalog/'),
  /** Identity-only search over existing external organizations. */
  publicOrganizations: (search = '') => {
    const term = search.trim()
    const qs = term ? `?search=${encodeURIComponent(term)}` : ''
    return api.get<PublicOrganizationOption[]>(
      `/api/public/reservations/organizations/${qs}`,
    )
  },
  publicReservationResources: (id: number, params?: Record<string, string>) => {
    const qs = new URLSearchParams(params).toString()
    return api.get<{ facility_id: number; resources: FacilityResource[] }>(
      `/api/public/reservations/facilities/${id}/resources/${qs ? `?${qs}` : ''}`,
    )
  },
  facility: (id: number) => api.get<Facility>(`/api/facilities/${id}/`),
  // --- Admin facility management (GSU staff only) --------------------
  createFacility: (payload: FacilityPayload | FormData) =>
    payload instanceof FormData
      ? api.postForm<Facility>('/api/facilities/', payload)
      : api.post<Facility>('/api/facilities/', payload),
  updateFacility: (id: number, payload: Partial<FacilityPayload> | FormData) =>
    payload instanceof FormData
      ? api.patchForm<Facility>(`/api/facilities/${id}/`, payload)
      : api.patch<Facility>(`/api/facilities/${id}/`, payload),
  /** 204 for a hard delete (no body), 200 with `archived: true` otherwise. */
  deleteFacility: (id: number) =>
    api.delete<{ archived?: boolean; detail?: string } | undefined>(
      `/api/facilities/${id}/`,
    ),
  /** Re-enables an archived/disabled facility (PATCH is_active=true). */
  restoreFacility: (id: number) =>
    api.patch<Facility>(`/api/facilities/${id}/`, { is_active: true }),
  // --- Facility image gallery ---------------------------------------
  facilityImages: (id: number) =>
    api.get<{ images: FacilityImage[] }>(`/api/facilities/${id}/images/`),
  /** Uploads one or more gallery images under the repeated `images` field. */
  uploadFacilityImages: (id: number, files: File[]) => {
    const form = new FormData()
    for (const file of files) form.append('images', file)
    return api.postForm<{ images: FacilityImage[] }>(`/api/facilities/${id}/images/`, form)
  },
  deleteFacilityImage: (id: number, imageId: number) =>
    api.delete<{ images: FacilityImage[] }>(`/api/facilities/${id}/images/${imageId}/`),
  setPrimaryFacilityImage: (id: number, imageId: number) =>
    api.post<{ images: FacilityImage[] }>(
      `/api/facilities/${id}/images/${imageId}/primary/`,
    ),
  reorderFacilityImages: (id: number, order: number[]) =>
    api.post<{ images: FacilityImage[] }>(`/api/facilities/${id}/images/order/`, { order }),
  /**
   * Resources/equipment assigned to a facility (the DB is the source of
   * truth). Optional `date`/`start`/`end` params make `availability` reflect
   * the window being reserved.
   */
  facilityResources: (id: number, params?: Record<string, string>) => {
    const qs = new URLSearchParams(params).toString()
    return api.get<{ facility_id: number; resources: FacilityResource[] }>(
      `/api/facilities/${id}/resources/${qs ? `?${qs}` : ''}`,
    )
  },
  trackPublicReservation: (token: string) =>
    api.post<PublicReservationTracking>('/api/public/reservations/track/', { token }),
  trackReservationById: (reservation_id: string) =>
    api.post<PublicReservationTracking>('/api/public/reservations/track/', {
      reservation_id,
    }),
  publicReservationEditDetails: (reservation_id: string) =>
    api.post<PublicReservationEditDetails>('/api/public/reservations/edit-details/', { reservation_id }),
  requestPublicReservationEditOTP: (reservation_id: string, payload: ResubmitReservationPayload) =>
    api.post<ReservationEditOTPResponse>('/api/public/reservations/request-edit-otp/', {
      reservation_id,
      ...payload,
    }),
  resendPublicReservationEditOTP: (reservation_id: string, verification_session: string) =>
    api.post<ReservationEditOTPResponse>('/api/public/reservations/resend-edit-otp/', {
      reservation_id,
      verification_session,
    }),
  verifyPublicReservationEditOTP: (reservation_id: string, verification_session: string, otp: string) =>
    api.post<PublicReservationTracking>('/api/public/reservations/verify-edit-otp/', {
      reservation_id,
      verification_session,
      otp,
    }),
  uploadPublicApprovalLetter: (reservation_id: string, file: File) => {
    const form = new FormData()
    form.append('reservation_id', reservation_id)
    form.append('approval_letter_image', file)
    return api.postForm<PublicReservationTracking>(
      '/api/public/reservations/approval-letter/',
      form,
    )
  },
  requestPublicRescheduleOTP: (
    reservation_id: string,
    payload: RescheduleRequestPayload,
  ) =>
    api.post<ReservationEditOTPResponse>(
      '/api/public/reservations/request-reschedule-otp/',
      { reservation_id, ...payload },
    ),
  verifyPublicRescheduleOTP: (
    reservation_id: string,
    verification_session: string,
    otp: string,
  ) =>
    api.post<PublicReservationTracking>(
      '/api/public/reservations/verify-reschedule-otp/',
      { reservation_id, verification_session, otp },
    ),
  submitPublicReservation: (payload: CreateReservationPayload) => {
    if (!payload.approval_letter_image) {
      return api.post<PublicReservationSubmission>('/api/public/reservations/submit/', payload)
    }
    const { approval_letter_image, ...fields } = payload
    const form = new FormData()
    Object.entries(fields).forEach(([key, value]) => {
      if (value !== undefined && value !== null) {
        form.append(key, Array.isArray(value) ? JSON.stringify(value) : String(value))
      }
    })
    form.append('approval_letter_image', approval_letter_image)
    return api.postForm<PublicReservationSubmission>('/api/public/reservations/submit/', form)
  },
  /**
   * Admin configuration of facility <-> resource assignments (staff only).
   * The list is filterable by facility; `include_inactive=true` also returns
   * deactivated assignments so staff can restore them.
   */
  facilityResourceAssignments: (params?: {
    facility?: number
    include_inactive?: string
  }) => {
    const qs = new URLSearchParams(
      Object.entries(params ?? {})
        .filter(([, value]) => value !== undefined && value !== '')
        .map(([key, value]) => [key, String(value)]),
    ).toString()
    return api.get<FacilityResource[]>(
      `/api/facility-resources/${qs ? `?${qs}` : ''}`,
    )
  },
  createFacilityResource: (payload: FacilityResourcePayload) =>
    api.post<FacilityResource>('/api/facility-resources/', payload),
  updateFacilityResource: (id: number, payload: Partial<FacilityResourcePayload>) =>
    api.patch<FacilityResource>(`/api/facility-resources/${id}/`, payload),
  deleteFacilityResource: (id: number) =>
    api.delete<void>(`/api/facility-resources/${id}/`),

  equipment: (params?: Record<string, string>) => {
    const qs = new URLSearchParams(params).toString()
    return api.get<Equipment[]>(`/api/equipment/${qs ? `?${qs}` : ''}`)
  },
  equipmentItem: (id: number) => api.get<Equipment>(`/api/equipment/${id}/`),
  equipmentStats: () => api.get<EquipmentStats>('/api/equipment/stats/'),
  // --- Image gallery -------------------------------------------------
  equipmentImages: (id: number) =>
    api.get<{ images: EquipmentImage[] }>(`/api/equipment/${id}/images/`),
  /**
   * Uploads one or more new gallery images.
   *
   * The backend field name is `images`, repeated once per file — never a
   * filename string. Resolves with the images that were just created, in the
   * order they were sent.
   */
  uploadEquipmentImages: (id: number, files: File[]) => {
    const form = new FormData()
    for (const file of files) form.append('images', file)
    return api.postForm<{ images: EquipmentImage[] }>(`/api/equipment/${id}/images/`, form)
  },
  deleteEquipmentImage: (id: number, imageId: number) =>
    api.delete<{ images: EquipmentImage[] }>(`/api/equipment/${id}/images/${imageId}/`),
  setPrimaryEquipmentImage: (id: number, imageId: number) =>
    api.post<{ images: EquipmentImage[] }>(
      `/api/equipment/${id}/images/${imageId}/primary/`,
    ),
  reorderEquipmentImages: (id: number, order: number[]) =>
    api.post<{ images: EquipmentImage[] }>(`/api/equipment/${id}/images/order/`, { order }),
  equipmentCategories: () => api.get<EquipmentCategory[]>('/api/equipment-categories/'),
  equipmentMaintenance: (id: number) =>
    api.get<MaintenanceRecord[]>(`/api/equipment/${id}/maintenance/`),
  equipmentHistory: (id: number) =>
    api.get<EquipmentHistoryItem[]>(`/api/equipment/${id}/history/`),
  createEquipment: (payload: EquipmentPayload | FormData) =>
    payload instanceof FormData
      ? api.postForm<Equipment>('/api/equipment/', payload)
      : api.post<Equipment>('/api/equipment/', payload),
  updateEquipment: (id: number, payload: EquipmentPayload | FormData) =>
    payload instanceof FormData
      ? api.patchForm<Equipment>(`/api/equipment/${id}/`, payload)
      : api.patch<Equipment>(`/api/equipment/${id}/`, payload),
  /**
   * Deletes fresh equipment (HTTP 204, so the body is `undefined`) or archives
   * equipment with history (HTTP 200 with `archived: true`). Callers must
   * tolerate the missing body.
   */
  deleteEquipment: (id: number) =>
    api.delete<{ archived?: boolean; detail?: string } | undefined>(
      `/api/equipment/${id}/`,
    ),
  restoreEquipment: (id: number) =>
    api.patch<Equipment>(`/api/equipment/${id}/`, { is_active: true }),
  equipmentSetMaintenance: (id: number, payload: { quantity: number; reason?: string }) =>
    api.post<MaintenanceRecord>(`/api/equipment/${id}/maintenance/`, payload),
  resolveMaintenance: (id: number) =>
    api.post<MaintenanceRecord>(`/api/maintenance/${id}/resolve/`),
  reportEquipmentIssue: (id: number, payload: FormData) =>
    api.postForm<MaintenanceRecord>(`/api/equipment/${id}/report_issue/`, payload),
  /**
   * Revise the caller's own OPEN report in place. The backend accepts only the
   * issue type, description, and photo and enforces ownership from the
   * authenticated request, so no duplicate record is created.
   */
  editEquipmentIssue: (recordId: number, payload: FormData) =>
    api.patchForm<MaintenanceRecord>(`/api/maintenance/${recordId}/edit/`, payload),

  reservations: (filters: ReservationFilters = {}) => {
    const qs = new URLSearchParams()
    for (const [key, value] of Object.entries(filters)) {
      if (value !== undefined && value !== null && value !== '') {
        qs.set(key, String(value))
      }
    }
    return api.get<Paginated<ReservationSummary>>(`/api/reservations/?${qs}`)
  },
  campusUsers: (search: string) =>
    api.get<{ results: CampusUserOption[] }>(
      `/api/reservations/users/?search=${encodeURIComponent(search)}`,
    ),
  campusUser: (id: number) =>
    api.get<{ results: CampusUserOption[] }>(`/api/reservations/users/?id=${id}`),
  reservation: (id: number) => api.get<ReservationDetail>(`/api/reservations/${id}/`),
  createReservation: (payload: CreateReservationPayload) => {
    if (!payload.approval_letter_image) return api.post<ReservationDetail>('/api/reservations/', payload)
    const { approval_letter_image, ...fields } = payload
    const form = new FormData()
    Object.entries(fields).forEach(([key, value]) => {
      if (value !== undefined && value !== null) {
        form.append(key, Array.isArray(value) ? JSON.stringify(value) : String(value))
      }
    })
    form.append('approval_letter_image', approval_letter_image)
    return api.postForm<ReservationDetail>('/api/reservations/', form)
  },
  uploadApprovalLetterImage: (id: number, file: File) => {
    const form = new FormData()
    form.append('approval_letter_image', file)
    return api.postForm<ReservationDetail>(`/api/reservations/${id}/approval-letter-image/`, form)
  },
  reservationApprovalLetterFile: (id: number) =>
    `/api/reservations/${id}/approval-letter-image/file/`,
  /**
   * Staff-only direct revision of a PENDING reservation. Requester edits use
   * the OTP endpoints below.
   */
  resubmitReservation: (id: number, payload: ResubmitReservationPayload) =>
    api.post<ReservationDetail>(`/api/reservations/${id}/resubmit/`, payload),
  requestReservationEditOTP: (id: number, payload: ResubmitReservationPayload) =>
    api.post<ReservationEditOTPResponse>(`/api/reservations/${id}/request-edit-otp/`, payload),
  resendReservationEditOTP: (id: number, verification_session: string) =>
    api.post<ReservationEditOTPResponse>(`/api/reservations/${id}/resend-edit-otp/`, {
      verification_session,
    }),
  verifyReservationEditOTP: (id: number, verification_session: string, otp: string) =>
    api.post<ReservationDetail>(`/api/reservations/${id}/verify-edit-otp/`, {
      verification_session,
      otp,
    }),
  /** Staff-only: save the payment type and amount received; backend derives the requirement. */
  updateReservationPayment: (
    id: number,
    payload: {
      payment_type: 'DOWN_PAYMENT' | 'FULL_PAYMENT'
      amount_paid: string
    },
  ) =>
    api.post<{ detail: string; payment: ReservationPaymentInfo }>(
      `/api/reservations/${id}/payments/`,
      payload,
    ),
  reservationAction: (id: number, action: string, body: Record<string, unknown> = {}) =>
    api.post<
      ReservationDetail & {
        /** Present on the request_changes action only. */
        revision_email_sent?: boolean
        revision_email_detail?: string
      }
    >(`/api/reservations/${id}/${action}/`, body),
  /** Staff-only: resend the approval email for an approved reservation. */
  retryApprovalEmail: (id: number) =>
    api.post<{
      detail: string
      approval_email_status: string
      approval_email_status_label: string
    }>(`/api/reservations/${id}/retry_approval_email/`, {}),
  retryApprovalDocument: (id: number) =>
    api.post<ReservationDetail>(`/api/reservations/${id}/retry_approval_document/`, {}),
  resendApprovalEmail: (id: number) =>
    api.post<{
      detail: string
      approval_email_status: string
      approval_email_status_label: string
      approval_email_sent_at: string | null
      approval_email_attempts: number
    }>(`/api/reservations/${id}/resend_approval_email/`, {}),
  approvalDocument: (id: number, preview = false) =>
    `/api/reservations/${id}/approval-document/${preview ? '?preview=1' : ''}`,
  approvalDocumentDocx: (id: number) =>
    `/api/reservations/${id}/approval-document-docx/`,
  routingLetter: (id: number, kind: 'gso' | 'cas', preview = false) =>
    `/api/reservations/${id}/routing-letter/?kind=${kind}${preview ? '&preview=1' : ''}`,
  reservationActionForm: (id: number, action: string, form: FormData) =>
    api.postForm<ReservationDetail>(`/api/reservations/${id}/${action}/`, form),
  reservationByCheckinCode: (code: string) =>
    api.get<ReservationDetail>(`/api/reservations/checkin/${code}/`),

  checkAvailability: (payload: {
    facility_id: number
    date: string
    start_time: string
    end_time: string
    items: { equipment_id: number; quantity: number; operator?: boolean }[]
    /** Staff only: EXTERNAL enables the external-organization fee estimate. */
    requester_type?: RequesterType
    /**
     * Edit mode only: the reservation being revised. Its own current slot
     * moves with the reservation, so it must not count as a conflict against
     * itself. Honoured server-side for the owner or staff only.
     */
    exclude_id?: number
  }, publicFlow = false) => api.post<AvailabilityCheck>(
    publicFlow ? '/api/public/reservations/availability/' : '/api/availability/check/',
    payload,
  ),
  bookedDates: (params: {
    facility_id: number
    start: string
    end: string
    exclude_id?: number
  }) => {
    const qs = new URLSearchParams({
      facility_id: String(params.facility_id),
      start: params.start,
      end: params.end,
    })
    if (params.exclude_id) qs.set('exclude_id', String(params.exclude_id))
    return api.get<BookedDateEvent[]>(`/api/public/reservations/booked-dates/?${qs.toString()}`)
  },
  recommendResources: (payload: {
    event_type: string
    event_name?: string
    expected_participants: number
    facility_id?: number
    purpose?: string
    special_requirements?: string
    date?: string
    start_time?: string
    end_time?: string
    /** Staff only: EXTERNAL enables the external-organization fee estimate. */
    requester_type?: RequesterType
  }, publicFlow = false) =>
    api.post<{ recommendations: Recommendation[]; pricing: PricingQuote }>(
      publicFlow ? '/api/public/reservations/recommendations/' : '/api/availability/resources/',
      payload,
    ),

  calendarEvents: (params: {
    start: string
    end: string
    facility?: string | number
    status?: string
    equipment?: string | number
  }) => {
    const qs = new URLSearchParams()
    qs.set('start', params.start)
    qs.set('end', params.end)
    if (params.facility) qs.set('facility', String(params.facility))
    if (params.status) qs.set('status', params.status)
    if (params.equipment) qs.set('equipment', String(params.equipment))
    return api.get<CalendarEvent[]>(`/api/calendar/events/?${qs.toString()}`)
  },



  summary: () => api.get<DashboardSummary>('/api/analytics/summary/'),
  trends: (months = 6) => api.get<TrendPoint[]>(`/api/analytics/trends/?months=${months}`),
  utilization: (days = 30) =>
    api.get<Utilization>(`/api/analytics/utilization/?days=${days}`),
  requesterBreakdown: (days = 365) =>
    api.get<RequesterBreakdown>(`/api/analytics/requester-breakdown/?days=${days}`),
  insights: () => api.get<Insights>('/api/analytics/insights/'),

  reports: () => api.get<ReportDefinition[]>('/api/reports/'),
  report: (slug: string, range?: { from?: string; to?: string }) => {
    const qs = new URLSearchParams()
    if (range?.from) qs.set('from', range.from)
    if (range?.to) qs.set('to', range.to)
    const suffix = qs.toString() ? `?${qs}` : ''
    return api.get<ReportDetail>(`/api/reports/${slug}/${suffix}`)
  },
  reportExportUrl: (slug: string, format: 'csv' | 'xlsx', range?: { from?: string; to?: string }) => {
    const qs = new URLSearchParams()
    if (range?.from) qs.set('from', range.from)
    if (range?.to) qs.set('to', range.to)
    const suffix = qs.toString() ? `?${qs}` : ''
    return `/api/reports/${slug}/export/${format}/${suffix}`
  },

  notifications: (params?: { unread?: boolean; page?: number }) => {
    const qs = new URLSearchParams()
    if (params?.unread) qs.set('unread', 'true')
    if (params?.page) qs.set('page', String(params.page))
    return api.get<Paginated<Notification>>(`/api/notifications/?${qs}`)
  },
  unreadNotifications: () => api.get<{ count: number }>('/api/notifications/unread_count/'),
  markNotificationRead: (id: number) =>
    api.post<Notification>(`/api/notifications/${id}/mark_read/`),
  markAllNotificationsRead: () => api.post<{ count: number }>('/api/notifications/mark_all_read/'),

  /**
   * Staff-only: active possible-no-show alerts plus overdue reservations
   * awaiting a no-show review (both refreshed/computed by the backend).
   */
  noShowAlerts: () =>
    api.get<NoShowAlertsResponse>('/api/notifications/no-show-alerts/'),
  acknowledgeNoShowAlert: (id: number) =>
    api.post<NoShowAlert>(`/api/notifications/no-show-alerts/${id}/acknowledge/`),
  acknowledgeAllNoShowAlerts: () =>
    api.post<{ acknowledged: number; unread: number }>(
      '/api/notifications/no-show-alerts/acknowledge-all/',
    ),

  pushPublicKey: () => api.get<{ public_key: string }>('/api/push/public-key/'),
  pushSubscriptions: () => api.get<PushDevice[]>('/api/push/subscriptions/'),
  registerPushSubscription: (body: PushSubscriptionPayload) =>
    api.post<PushDevice>('/api/push/subscriptions/', {
      device_name: body.device_name,
      endpoint: body.endpoint,
      p256dh: body.keys.p256dh,
      auth: body.keys.auth,
    }),
  updatePushSubscription: (id: number, active: boolean) =>
    api.patch<PushDevice>(`/api/push/subscriptions/${id}/`, { active }),
  removePushSubscription: (id: number) => api.delete<void>(`/api/push/subscriptions/${id}/`),

  chatbot: (message: string) =>
    api.post<ChatbotResponse>('/api/chatbot/', { message }),

}

/**
 * Authenticated binary GET: same token + refresh handling as `request`, but
 * resolves the raw body (used for letter PDF/DOCX downloads and previews —
 * an <embed>/<iframe> cannot attach an Authorization header itself).
 */
async function requestBlob(path: string, retry = true, init: RequestInit = {}): Promise<Blob> {
  const headers = new Headers(init.headers)
  const access = tokenStore.access
  if (access) headers.set('Authorization', `Bearer ${access}`)
  const response = await fetch(path, { ...init, headers })
  if (response.status === 401 && tokenStore.refresh && retry) {
    const refreshed = await refreshAccessToken()
    if (refreshed) return requestBlob(path, false, init)
  }
  if (!response.ok) {
    let message = `Request failed (${response.status})`
    try {
      const data = (await response.json()) as { detail?: string }
      if (data.detail) message = data.detail
    } catch {
      /* non-JSON error body */
    }
    throw new ApiError(response.status, message)
  }
  return response.blob()
}
