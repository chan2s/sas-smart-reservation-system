import { keepPreviousData, useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import {
  api,
  ApiError,
  endpoints,
  galleryChangeIsEmpty,
  type CreateReservationPayload,
  type EquipmentGalleryChange,
  type GalleryChange,
  type GalleryImageRef,
  type EquipmentPayload,
  type ReservationFilters,
  type ResubmitReservationPayload,
} from '@/lib/api'
import type {
  FacilityPayload,
  FacilityResourcePayload,
  Notification,
  Paginated,
  RequesterType,
} from '@/lib/types'
import type {
  AffiliationPayload,
  OrganizationFilters,
  OrganizationVerificationAction,
} from '@/lib/api'

// ---------------------------------------------------------------------------
// Facilities
// ---------------------------------------------------------------------------

export function useFacilities(params?: Record<string, string>, publicReservation = false) {
  return useQuery({
    queryKey: ['facilities', params, publicReservation],
    queryFn: () => publicReservation ? endpoints.publicReservationFacilities() : endpoints.facilities(params),
  })
}

export function useFacility(id: number | null) {
  return useQuery({
    queryKey: ['facility', id],
    queryFn: () => endpoints.facility(id as number),
    enabled: id != null,
  })
}

/**
 * Invalidate every cache a facility write touches, so the newly created or
 * edited facility appears in the admin list, the requester facility page, the
 * reservation wizard, and filters immediately — no manual refresh.
 */
function invalidateFacilities(queryClient: ReturnType<typeof useQueryClient>) {
  void queryClient.invalidateQueries({ queryKey: ['facilities'] })
  void queryClient.invalidateQueries({ queryKey: ['facility'] })
  void queryClient.invalidateQueries({ queryKey: ['summary'] })
}

export function useCreateFacility() {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: (payload: FormData) => endpoints.createFacility(payload),
    onSuccess: () => invalidateFacilities(queryClient),
  })
}

export function useUpdateFacility(id: number) {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: (payload: Partial<FacilityPayload> | FormData) =>
      endpoints.updateFacility(id, payload),
    onSuccess: () => invalidateFacilities(queryClient),
  })
}

export function useDeleteFacility(id: number) {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: () => endpoints.deleteFacility(id),
    onSuccess: () => invalidateFacilities(queryClient),
  })
}

/** Re-enables a disabled/archived facility (PATCH is_active=true). */
export function useRestoreFacility() {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: (id: number) => endpoints.restoreFacility(id),
    onSuccess: () => invalidateFacilities(queryClient),
  })
}

/**
 * Apply an admin's facility gallery edits, mirroring `useSaveEquipmentGallery`.
 *
 * Deletes, uploads, reorder, and primary-promotion run in order and any
 * failure rejects, so the modal never pretends the images were saved.
 */
export function useSaveFacilityGallery() {
  const queryClient = useQueryClient()

  return async (facilityId: number, change: GalleryChange) => {
    if (galleryChangeIsEmpty(change)) return

    for (const imageId of change.deleteIds) {
      await endpoints.deleteFacilityImage(facilityId, imageId)
    }

    const uploadedIds: number[] = []
    if (change.files.length > 0) {
      const response = await endpoints.uploadFacilityImages(facilityId, change.files)
      for (const image of response.images) {
        if (image.id != null) uploadedIds.push(image.id)
      }
    }

    const resolve = (ref: GalleryImageRef): number | null =>
      'id' in ref ? ref.id : uploadedIds[ref.fileIndex] ?? null

    const order = change.order
      .map(resolve)
      .filter((id): id is number => id != null)
    if (order.length > 0 && order.length === change.order.length) {
      await endpoints.reorderFacilityImages(facilityId, order)
    }

    if (change.primary) {
      const primaryId = resolve(change.primary)
      if (primaryId != null) {
        await endpoints.setPrimaryFacilityImage(facilityId, primaryId)
      }
    }

    await queryClient.invalidateQueries({ queryKey: ['facilities'] })
    await queryClient.invalidateQueries({ queryKey: ['facility', facilityId] })
    await queryClient.invalidateQueries({ queryKey: ['summary'] })
  }
}

/**
 * Resources/equipment assigned to a facility. The wizard uses this instead of
 * the global equipment list so a requester only ever sees resources that
 * belong to the facility they picked.
 *
 * The facility payload also exposes the derived list of configured built-in
 * amenities (``built_in_amenities``), which the reservation wizard uses to
 * know which equipment the facility already provides.
 */
export function useFacilityResources(
  id: number | null,
  params?: Record<string, string>,
  publicReservation = false,
) {
  return useQuery({
    queryKey: ['facility-resources', id, params, publicReservation],
    queryFn: () => publicReservation
      ? endpoints.publicReservationResources(id as number, params)
      : endpoints.facilityResources(id as number, params),
    enabled: id != null,
  })
}

/**
 * Admin view of one facility's resource assignments (staff only).
 *
 * Distinct from {@link useFacilityResources}: that one is the reservation
 * form's read of *selectable* resources, while this one is the configuration
 * list and can include deactivated assignments.
 */
export function useFacilityResourceAssignments(
  facilityId: number | null,
  includeInactive = false,
) {
  return useQuery({
    queryKey: ['facility-resource-assignments', facilityId, includeInactive],
    queryFn: () =>
      endpoints.facilityResourceAssignments({
        facility: facilityId as number,
        ...(includeInactive ? { include_inactive: 'true' } : {}),
      }),
    enabled: facilityId != null,
  })
}

/** Admin mutations that keep the reservation form's resource list in sync. */
function invalidateFacilityResources(queryClient: ReturnType<typeof useQueryClient>) {
  void queryClient.invalidateQueries({ queryKey: ['facility-resource-assignments'] })
  void queryClient.invalidateQueries({ queryKey: ['facility-resources'] })
  void queryClient.invalidateQueries({ queryKey: ['facility'] })
}

export function useCreateFacilityResource() {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: (payload: FacilityResourcePayload) =>
      endpoints.createFacilityResource(payload),
    onSuccess: () => invalidateFacilityResources(queryClient),
  })
}

export function useUpdateFacilityResource() {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: ({
      id,
      ...payload
    }: Partial<FacilityResourcePayload> & { id: number }) =>
      endpoints.updateFacilityResource(id, payload),
    onSuccess: () => invalidateFacilityResources(queryClient),
  })
}

export function useDeleteFacilityResource() {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: (id: number) => endpoints.deleteFacilityResource(id),
    onSuccess: () => invalidateFacilityResources(queryClient),
  })
}

// ---------------------------------------------------------------------------
// Equipment
// ---------------------------------------------------------------------------

export function useEquipment(params?: Record<string, string>) {
  return useQuery({
    queryKey: ['equipment', params],
    queryFn: () => endpoints.equipment(params),
  })
}

export function useEquipmentItem(id: number | null) {
  return useQuery({
    queryKey: ['equipment-item', id],
    queryFn: () => endpoints.equipmentItem(id as number),
    enabled: id != null,
  })
}

export function useEquipmentStats() {
  return useQuery({
    queryKey: ['equipment-stats'],
    queryFn: () => endpoints.equipmentStats(),
  })
}

export function useEquipmentCategories() {
  return useQuery({
    queryKey: ['equipment-categories'],
    queryFn: () => endpoints.equipmentCategories(),
  })
}

export function useEquipmentMaintenance(id: number | null) {
  return useQuery({
    queryKey: ['equipment-maintenance', id],
    queryFn: () => endpoints.equipmentMaintenance(id as number),
    enabled: id != null,
  })
}

export function useReportEquipmentIssue(equipmentId: number) {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: (payload: FormData) => endpoints.reportEquipmentIssue(equipmentId, payload),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['equipment'] })
      void queryClient.invalidateQueries({ queryKey: ['equipment-maintenance'] })
      void queryClient.invalidateQueries({ queryKey: ['equipment-stats'] })
      void queryClient.invalidateQueries({ queryKey: ['summary'] })
    },
  })
}

/**
 * Update the caller's own open report for one piece of equipment.
 *
 * The same caches as reporting are invalidated so the detail page's
 * `my_open_report`, the maintenance list, and the stats stay in sync after an
 * edit — and the report count never changes.
 */
export function useEditEquipmentIssue(equipmentId: number) {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: ({ recordId, payload }: { recordId: number; payload: FormData }) =>
      endpoints.editEquipmentIssue(recordId, payload),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['equipment-item', equipmentId] })
      void queryClient.invalidateQueries({ queryKey: ['equipment'] })
      void queryClient.invalidateQueries({ queryKey: ['equipment-maintenance'] })
      void queryClient.invalidateQueries({ queryKey: ['equipment-stats'] })
      void queryClient.invalidateQueries({ queryKey: ['summary'] })
    },
  })
}

export function useCreateEquipment() {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: (payload: EquipmentPayload | FormData) => endpoints.createEquipment(payload),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['equipment'] })
      void queryClient.invalidateQueries({ queryKey: ['equipment-stats'] })
      void queryClient.invalidateQueries({ queryKey: ['summary'] })
    },
  })
}

export function useUpdateEquipment(id: number) {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: (payload: EquipmentPayload | FormData) => endpoints.updateEquipment(id, payload),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['equipment'] })
      void queryClient.invalidateQueries({ queryKey: ['equipment-item', id] })
      void queryClient.invalidateQueries({ queryKey: ['equipment-stats'] })
      void queryClient.invalidateQueries({ queryKey: ['summary'] })
    },
  })
}

export function useDeleteEquipment(id: number) {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: () => endpoints.deleteEquipment(id),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['equipment'] })
      void queryClient.invalidateQueries({ queryKey: ['equipment-item', id] })
      void queryClient.invalidateQueries({ queryKey: ['equipment-stats'] })
      void queryClient.invalidateQueries({ queryKey: ['summary'] })
      // Deleting/archiving changes which resources a facility may offer, so
      // the configuration and reservation-form lists must refetch too.
      invalidateFacilityResources(queryClient)
    },
  })
}

export function useRestoreEquipment(id: number) {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: () => endpoints.restoreEquipment(id),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['equipment'] })
      void queryClient.invalidateQueries({ queryKey: ['equipment-item', id] })
      void queryClient.invalidateQueries({ queryKey: ['equipment-stats'] })
      void queryClient.invalidateQueries({ queryKey: ['summary'] })
      // A restored item and its preserved assignments become visible again.
      invalidateFacilityResources(queryClient)
    },
  })
}

/**
 * Applies an admin's gallery edits to an equipment item.
 *
 * The work is split across the gallery endpoints because a multipart PATCH
 * cannot express "delete this one, reorder the rest, and promote that one":
 *   1. delete the images the admin removed,
 *   2. upload the new Files (the field name is `images`, repeated per File),
 *   3. reorder the surviving images (ids only known after the upload),
 *   4. promote the chosen primary image.
 *
 * Every step is awaited in order and any failure rejects, so the modal can
 * report a real error instead of pretending the images were saved. Caches are
 * invalidated only after the whole change set succeeds.
 */
export function useSaveEquipmentGallery() {
  const queryClient = useQueryClient()

  return async (equipmentId: number, change: EquipmentGalleryChange) => {
    if (galleryChangeIsEmpty(change)) return

    for (const imageId of change.deleteIds) {
      await endpoints.deleteEquipmentImage(equipmentId, imageId)
    }

    // New files are addressed by index until the backend assigns ids; the
    // upload response returns the created images in the order they were sent.
    const uploadedIds: number[] = []
    if (change.files.length > 0) {
      const response = await endpoints.uploadEquipmentImages(equipmentId, change.files)
      for (const image of response.images) {
        if (image.id != null) uploadedIds.push(image.id)
      }
    }

    const resolve = (ref: GalleryImageRef): number | null =>
      'id' in ref ? ref.id : uploadedIds[ref.fileIndex] ?? null

    const order = change.order
      .map(resolve)
      .filter((id): id is number => id != null)
    // Only reorder when every image resolved — a partial list would be
    // rejected by the backend (it must name every gallery image exactly once).
    if (order.length > 0 && order.length === change.order.length) {
      await endpoints.reorderEquipmentImages(equipmentId, order)
    }

    if (change.primary) {
      const primaryId = resolve(change.primary)
      if (primaryId != null) {
        await endpoints.setPrimaryEquipmentImage(equipmentId, primaryId)
      }
    }

    await queryClient.invalidateQueries({ queryKey: ['equipment'] })
    await queryClient.invalidateQueries({ queryKey: ['equipment-item', equipmentId] })
    await queryClient.invalidateQueries({ queryKey: ['equipment-stats'] })
    await queryClient.invalidateQueries({ queryKey: ['summary'] })
  }
}

export function useEquipmentHistory(id: number | null, enabled = true) {
  return useQuery({
    queryKey: ['equipment-history', id],
    queryFn: () => endpoints.equipmentHistory(id as number),
    enabled: id != null && enabled,
  })
}

export function useSetEquipmentMaintenance(id: number) {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: (payload: { quantity: number; reason?: string }) =>
      endpoints.equipmentSetMaintenance(id, payload),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['equipment'] })
      void queryClient.invalidateQueries({ queryKey: ['equipment-item', id] })
      void queryClient.invalidateQueries({ queryKey: ['equipment-maintenance'] })
      void queryClient.invalidateQueries({ queryKey: ['equipment-stats'] })
      void queryClient.invalidateQueries({ queryKey: ['summary'] })
    },
  })
}

export function useResolveMaintenance(equipmentId: number) {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: (recordId: number) => endpoints.resolveMaintenance(recordId),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['equipment'] })
      void queryClient.invalidateQueries({ queryKey: ['equipment-item', equipmentId] })
      void queryClient.invalidateQueries({ queryKey: ['equipment-maintenance'] })
      void queryClient.invalidateQueries({ queryKey: ['equipment-stats'] })
      void queryClient.invalidateQueries({ queryKey: ['summary'] })
    },
  })
}

// ---------------------------------------------------------------------------
// Reservations
// ---------------------------------------------------------------------------

export function useReservations(filters: ReservationFilters = {}, enabled = true) {
  return useQuery({
    queryKey: ['reservations', filters],
    queryFn: () => endpoints.reservations(filters),
    placeholderData: keepPreviousData,
    enabled,
  })
}

export function useReservationCounts() {
  return useQuery({
    queryKey: ['reservation-counts'],
    queryFn: () => api.get<Record<string, number>>('/api/reservations/counts/'),
  })
}

export function useReservation(id: number | null) {
  const validId = typeof id === 'number' && Number.isInteger(id) && id > 0
  return useQuery({
    queryKey: ['reservation', id],
    queryFn: () => endpoints.reservation(id as number),
    enabled: validId,
    // A deleted or unknown reservation is a definitive 404, not a transient
    // failure — retrying only repeats the same request.
    retry: (failureCount, error) =>
      !(error instanceof ApiError && error.status === 404) && failureCount < 1,
  })
}

/** Staff-only campus-user directory for "reserve on behalf of" search. */
export function useCampusUsers(search: string, enabled = true) {
  return useQuery({
    queryKey: ['campus-users', search],
    queryFn: () => endpoints.campusUsers(search),
    enabled,
  })
}

/**
 * One campus user by id — used to prefill the requester when a rebook wizard is
 * opened from an expired reservation.
 */
export function useCampusUser(id: number | null) {
  return useQuery({
    queryKey: ['campus-user', id],
    queryFn: () => endpoints.campusUser(id as number),
    enabled: id != null && id > 0,
    select: (data) => data.results[0] ?? null,
  })
}

export function useCreateReservation(publicReservation = false) {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: (payload: CreateReservationPayload) => publicReservation
      ? endpoints.submitPublicReservation(payload)
      : endpoints.createReservation(payload),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['reservations'] })
      void queryClient.invalidateQueries({ queryKey: ['calendar-events'] })
      void queryClient.invalidateQueries({ queryKey: ['summary'] })
    },
  })
}

export function useUploadApprovalLetterImage(id: number) {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: (file: File) => endpoints.uploadApprovalLetterImage(id, file),
    onSuccess: (reservation) => {
      queryClient.setQueryData(['reservation', id], reservation)
      void queryClient.invalidateQueries({ queryKey: ['reservations'] })
    },
  })
}

/**
 * Revise + resubmit a reservation that is awaiting review (the edit flow for
 * "administrator requested changes"). The reservation stays PENDING — this
 * only saves the revised details and re-enters the staff review queue.
 */
export function useResubmitReservation(id: number | null) {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: (payload: ResubmitReservationPayload) =>
      endpoints.resubmitReservation(id as number, payload),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['reservation', id] })
      void queryClient.invalidateQueries({ queryKey: ['reservations'] })
      void queryClient.invalidateQueries({ queryKey: ['calendar-events'] })
      void queryClient.invalidateQueries({ queryKey: ['summary'] })
      void queryClient.invalidateQueries({ queryKey: ['notifications'] })
    },
  })
}

export function useRetryApprovalEmail(id: number | null) {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: () => endpoints.retryApprovalEmail(id as number),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['reservation', id] })
      void queryClient.invalidateQueries({ queryKey: ['reservations'] })
    },
  })
}

export function useRetryApprovalDocument(id: number | null) {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: () => endpoints.retryApprovalDocument(id as number),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['reservation', id] })
      void queryClient.invalidateQueries({ queryKey: ['reservations'] })
    },
  })
}

export function useResendApprovalEmail(id: number | null) {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: () => endpoints.resendApprovalEmail(id as number),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['reservation', id] })
      void queryClient.invalidateQueries({ queryKey: ['reservations'] })
    },
  })
}

export function useReservationAction(id: number | null) {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: ({
      action,
      body,
    }: {
      action:
        | 'approve'
        | 'reject'
        | 'request_changes'
        | 'cancel'
        | 'check_in'
        | 'check_out'
        | 'mark-no-show'
        | 'approve-reschedule'
        | 'reject-reschedule'
        | 'request-reschedule-info'
      body?: Record<string, unknown>
    }) => endpoints.reservationAction(id as number, action, body),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['reservation', id] })
      void queryClient.invalidateQueries({ queryKey: ['reservations'] })
      // Status-tab badges and the calendar are derived from the same write.
      void queryClient.invalidateQueries({ queryKey: ['reservation-counts'] })
      void queryClient.invalidateQueries({ queryKey: ['calendar-events'] })
      void queryClient.invalidateQueries({ queryKey: ['summary'] })
      void queryClient.invalidateQueries({ queryKey: ['notifications'] })
    },
  })
}

export function useUpdateReservationPayment(id: number | null) {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: (payload: {
      payment_type: 'DOWN_PAYMENT' | 'FULL_PAYMENT'
      amount_paid: string
    }) => endpoints.updateReservationPayment(id as number, payload),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['reservation', id] })
      void queryClient.invalidateQueries({ queryKey: ['reservations'] })
      void queryClient.invalidateQueries({ queryKey: ['summary'] })
    },
  })
}

// ---------------------------------------------------------------------------
// Availability & recommendations
// ---------------------------------------------------------------------------

export function useAvailabilityCheck(publicReservation = false) {
  return useMutation({
    mutationFn: (payload: {
      facility_id: number
      date: string
      start_time: string
      end_time: string
      items: { equipment_id: number; quantity: number; operator?: boolean }[]
      requester_type?: RequesterType
    }) => endpoints.checkAvailability(payload, publicReservation),
  })
}

export function useRecommendResources(publicReservation = false) {
  return useMutation({
    mutationFn: (payload: {
      event_type: string
      event_name?: string
      expected_participants: number
      facility_id?: number
      purpose?: string
      special_requirements?: string
      date?: string
      start_time?: string
      end_time?: string
      requester_type?: RequesterType
    }) => endpoints.recommendResources(payload, publicReservation),
  })
}

// ---------------------------------------------------------------------------
// Calendar
// ---------------------------------------------------------------------------

export function useCalendarEvents(params: {
  start: string
  end: string
  facility?: string
  status?: string
  equipment?: string
}) {
  return useQuery({
    queryKey: ['calendar-events', params],
    queryFn: () => endpoints.calendarEvents(params),
  })
}

export function useBookedDates(params: {
  facilityId: number | null
  start: string
  end: string
  excludeId?: number | null
}) {
  return useQuery({
    queryKey: ['booked-dates', params.facilityId, params.start, params.end, params.excludeId],
    queryFn: () => endpoints.bookedDates({
      facility_id: params.facilityId!,
      start: params.start,
      end: params.end,
      exclude_id: params.excludeId ?? undefined,
    }),
    enabled: params.facilityId != null,
    staleTime: 60_000,
  })
}

// ---------------------------------------------------------------------------
// Analytics & reports
// ---------------------------------------------------------------------------

export function useDashboardSummary() {
  return useQuery({
    queryKey: ['summary'],
    queryFn: () => endpoints.summary(),
  })
}

export function useTrends(months = 6) {
  return useQuery({
    queryKey: ['trends', months],
    queryFn: () => endpoints.trends(months),
  })
}

export function useUtilization(days = 30) {
  return useQuery({
    queryKey: ['utilization', days],
    queryFn: () => endpoints.utilization(days),
  })
}

export function useInsights() {
  return useQuery({
    queryKey: ['insights'],
    queryFn: () => endpoints.insights(),
  })
}

export function useRequesterBreakdown(days = 365) {
  return useQuery({
    queryKey: ['requester-breakdown', days],
    queryFn: () => endpoints.requesterBreakdown(days),
  })
}

export function useReports() {
  return useQuery({
    queryKey: ['reports'],
    queryFn: () => endpoints.reports(),
  })
}

export function useReport(slug: string | null, range?: { from?: string; to?: string }) {
  return useQuery({
    queryKey: ['report', slug, range],
    queryFn: () => endpoints.report(slug as string, range),
    enabled: slug != null,
  })
}

// ---------------------------------------------------------------------------
// Notifications
// ---------------------------------------------------------------------------

export function useNotifications(params?: { unread?: boolean; page?: number }) {
  return useQuery({
    queryKey: ['notifications', params],
    queryFn: () => endpoints.notifications(params),
    refetchInterval: 60_000,
  })
}

export function useMarkNotificationRead() {
  const queryClient = useQueryClient()
  return useMutation<
    void,
    Error,
    Notification,
    {
      previousFeeds: [readonly unknown[], Paginated<Notification> | undefined][]
      previousCount: { count: number; notifications?: number; alerts?: number } | undefined
    }
  >({
    mutationFn: async (notification) => {
      if (notification.source === 'possible_no_show') {
        await endpoints.acknowledgeNoShowAlert(notification.id)
      } else {
        await endpoints.markNotificationRead(notification.id)
      }
    },
    onMutate: async (notification) => {
      await queryClient.cancelQueries({ queryKey: ['notifications'] })
      await queryClient.cancelQueries({ queryKey: ['unread-count'] })
      const previousFeeds = queryClient.getQueriesData<Paginated<Notification>>({
        queryKey: ['notifications'],
      })
      const previousCount = queryClient.getQueryData<{
        count: number
        notifications?: number
        alerts?: number
      }>(['unread-count'])
      queryClient.setQueriesData<Paginated<Notification>>(
        { queryKey: ['notifications'] },
        (feed) => feed && ({
          ...feed,
          results: feed.results.map((item) =>
            item.source === notification.source && item.id === notification.id
              ? { ...item, read: true }
              : item,
          ),
        }),
      )
      if (previousCount && !notification.read) {
        const isAlert = notification.source === 'possible_no_show'
        queryClient.setQueryData(['unread-count'], {
          ...previousCount,
          count: Math.max(0, previousCount.count - 1),
          notifications: Math.max(0, (previousCount.notifications ?? 0) - (isAlert ? 0 : 1)),
          alerts: Math.max(0, (previousCount.alerts ?? 0) - (isAlert ? 1 : 0)),
        })
      }
      return { previousFeeds, previousCount }
    },
    onError: (_error, _notification, context) => {
      context?.previousFeeds.forEach(([key, value]) => {
        queryClient.setQueryData(key, value)
      })
      if (context?.previousCount) {
        queryClient.setQueryData(['unread-count'], context.previousCount)
      }
    },
    onSettled: () => {
      void queryClient.invalidateQueries({ queryKey: ['notifications'] })
      void queryClient.invalidateQueries({ queryKey: ['unread-count'] })
      void queryClient.invalidateQueries({ queryKey: ['no-show-alerts'] })
    },
  })
}

export function useMarkAllNotificationsRead() {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: () => endpoints.markAllNotificationsRead(),
    onMutate: async () => {
      await queryClient.cancelQueries({ queryKey: ['notifications'] })
      await queryClient.cancelQueries({ queryKey: ['unread-count'] })
      const previousFeeds = queryClient.getQueriesData<Paginated<Notification>>({
        queryKey: ['notifications'],
      })
      const previousCount = queryClient.getQueryData<{
        count: number
        notifications?: number
        alerts?: number
      }>(['unread-count'])
      queryClient.setQueriesData<Paginated<Notification>>(
        { queryKey: ['notifications'] },
        (feed) => feed && ({
          ...feed,
          results: feed.results.map((item) => ({ ...item, read: true })),
        }),
      )
      if (previousCount) {
        queryClient.setQueryData(['unread-count'], {
          ...previousCount,
          count: 0,
          notifications: 0,
          alerts: 0,
        })
      }
      return { previousFeeds, previousCount }
    },
    onError: (_error, _variables, context) => {
      context?.previousFeeds.forEach(([key, value]) => {
        queryClient.setQueryData(key, value)
      })
      if (context?.previousCount) {
        queryClient.setQueryData(['unread-count'], context.previousCount)
      }
    },
    onSettled: () => {
      void queryClient.invalidateQueries({ queryKey: ['notifications'] })
      void queryClient.invalidateQueries({ queryKey: ['unread-count'] })
      void queryClient.invalidateQueries({ queryKey: ['no-show-alerts'] })
    },
  })
}

export function useUnreadCount(enabled = true) {
  return useQuery({
    queryKey: ['unread-count'],
    queryFn: () => endpoints.unreadNotifications(),
    refetchInterval: 60_000,
    enabled,
  })
}

/**
 * Active possible-no-show alerts (administrator only).
 *
 * The backend refreshes the alert rows before answering, so opening the bell or
 * the dashboard surfaces reservations that are already inside the warning
 * window even when no scheduler has run yet. Polled once a minute while mounted
 * to keep the stage and the count current.
 */
export function useNoShowAlerts(enabled = true) {
  return useQuery({
    queryKey: ['no-show-alerts'],
    queryFn: () => endpoints.noShowAlerts(),
    enabled,
    refetchInterval: 60_000,
    staleTime: 30_000,
  })
}

export function useAcknowledgeNoShowAlert() {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: (id: number) => endpoints.acknowledgeNoShowAlert(id),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['no-show-alerts'] })
      void queryClient.invalidateQueries({ queryKey: ['unread-count'] })
    },
  })
}

export function useAcknowledgeAllNoShowAlerts() {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: () => endpoints.acknowledgeAllNoShowAlerts(),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['no-show-alerts'] })
      void queryClient.invalidateQueries({ queryKey: ['unread-count'] })
    },
  })
}
// ---------------------------------------------------------------------------
// Chatbot
// ---------------------------------------------------------------------------

export function useChatbot() {
  return useMutation({
    mutationFn: (message: string) => endpoints.chatbot(message),
  })
}

// ---------------------------------------------------------------------------
// Affiliation + external organizations
// ---------------------------------------------------------------------------

export function useMyAffiliation() {
  return useQuery({
    queryKey: ['affiliation'],
    queryFn: () => api.myAffiliation(),
  })
}

/**
 * Seeded campus (INTERNAL) organizations for the register/affiliation pickers.
 *
 * The list is stable, so it is cached for the session.
 */
export function useInternalOrganizations(enabled = true) {
  return useQuery({
    queryKey: ['internal-organizations'],
    queryFn: () => api.internalOrganizations(),
    staleTime: 30 * 60 * 1000,
    enabled,
  })
}

/**
 * Set the caller's affiliation (and register an external organization).
 *
 * The backend derives the organization from the authenticated user, so the
 * cache for the caller's reservation gating is refreshed on success.
 */
export function useSetAffiliation() {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: (payload: AffiliationPayload) => api.setAffiliation(payload),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['affiliation'] })
      void queryClient.invalidateQueries({ queryKey: ['summary'] })
    },
  })
}

/**
 * Search existing external organizations for the public reservation form.
 *
 * Only runs once the requester has typed something, so opening the form does
 * not expose the registry; results are cached briefly per search term.
 */
export function usePublicOrganizations(search: string, enabled = true) {
  const term = search.trim()
  return useQuery({
    queryKey: ['public-organizations', term],
    queryFn: () => endpoints.publicOrganizations(term),
    enabled: enabled && term.length >= 2,
    staleTime: 60 * 1000,
  })
}

/** Staff verification queue. */
export function useOrganizations(params: OrganizationFilters = {}, enabled = true) {
  return useQuery({
    queryKey: ['organizations', params],
    queryFn: () => api.organizations(params),
    enabled,
    placeholderData: keepPreviousData,
  })
}

export function useOrganization(id: number | null) {
  return useQuery({
    queryKey: ['organization', id],
    queryFn: () => api.organization(id as number),
    enabled: id != null,
  })
}

export function useOrganizationReservations(id: number | null, page = 1) {
  return useQuery({
    queryKey: ['organization-reservations', id, page],
    queryFn: () => api.organizationReservations(id as number, page),
    enabled: id != null,
    placeholderData: keepPreviousData,
  })
}

export function useOrganizationDuplicates(enabled = true) {
  return useQuery({
    queryKey: ['organization-duplicates'],
    queryFn: () => api.organizationDuplicates(),
    enabled,
  })
}

export function useUpdateOrganization() {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: ({
      id,
      payload,
    }: {
      id: number
      payload: Parameters<typeof api.updateOrganization>[1]
    }) => api.updateOrganization(id, payload),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['organizations'] })
      void queryClient.invalidateQueries({ queryKey: ['organization'] })
      void queryClient.invalidateQueries({ queryKey: ['organization-duplicates'] })
    },
  })
}

export function useVerifyOrganization() {
  const queryClient = useQueryClient()
  return useMutation({
    mutationFn: ({
      id,
      action,
      notes,
    }: {
      id: number
      action: OrganizationVerificationAction
      notes?: string
    }) => api.verifyOrganization(id, action, notes),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ['organizations'] })
      void queryClient.invalidateQueries({ queryKey: ['organization'] })
      void queryClient.invalidateQueries({ queryKey: ['organization-duplicates'] })
      void queryClient.invalidateQueries({ queryKey: ['affiliation'] })
    },
  })
}

// ---------------------------------------------------------------------------
// Returning Booker Autofill (Phase 2)
// ---------------------------------------------------------------------------

/**
 * Start a returning-booker lookup via phone number and requester type.
 *
 * Returns a verification session ID and sends an OTP to the email on file.
 * Saved details are only released after the verification step succeeds.
 */
export function useStartBookerLookup() {
  return useMutation({
    mutationFn: ({ phone, requester_type }: {
      phone: string
      requester_type: 'CAMPUS' | 'EXTERNAL'
    }) => api.bookerLookup(phone, requester_type),
  })
}

/**
 * Resend the OTP for an in-progress booker lookup.
 *
 * Available only within the TTL window and subject to a cooldown between
 * requests. Raises BookerLookupError if the session has expired or is invalid.
 */
export function useResendBookerOtp() {
  return useMutation({
    mutationFn: (verification_session: string) => api.bookerResend(verification_session),
  })
}

/**
 * Verify the OTP and retrieve saved organization/representative details.
 *
 * Returns a single-use booker_session token (consumed after the next
 * reservation submission) and the saved details eligible for autofill.
 * Raises BookerLookupError on incorrect OTP, expired session, or exceeded
 * attempts.
 */
export function useVerifyBookerOtp() {
  return useMutation({
    mutationFn: ({
      verification_session,
      otp,
    }: {
      verification_session: string
      otp: string
    }) => api.bookerVerify(verification_session, otp),
  })
}
