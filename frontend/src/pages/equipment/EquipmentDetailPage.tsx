import { useRef, useState } from 'react'
import { Link, useParams } from 'react-router-dom'
import {
  ArrowLeft,
  History,
  Pencil,
  RotateCcw,
  ShieldCheck,
  Trash2,
  TriangleAlert,
  Wrench,
} from 'lucide-react'
import { format } from 'date-fns'
import {
  useEditEquipmentIssue,
  useEquipmentCategories,
  useEquipmentHistory,
  useEquipmentItem,
  useReportEquipmentIssue,
  useRestoreEquipment,
  useSaveEquipmentGallery,
  useSetEquipmentMaintenance,
  useUpdateEquipment,
} from '@/hooks/queries'
import { EquipmentCarousel } from '@/components/equipment/EquipmentCarousel'
import { EquipmentImageViewer } from '@/components/equipment/EquipmentImageViewer'
import { useToast } from '@/components/ui/Toast'
import { useAuth } from '@/hooks/useAuth'
import { Button } from '@/components/ui/Button'
import { Card, CardHeader } from '@/components/ui/Card'
import { Badge } from '@/components/ui/Badge'
import { Modal } from '@/components/ui/Modal'
import { Field, Select, Textarea } from '@/components/ui/Form'
import { Skeleton, EmptyState } from '@/components/ui/Misc'
import { EquipmentFormModal } from '@/components/equipment/EquipmentFormModal'
import { MaintenanceModal } from '@/components/equipment/MaintenanceModal'
import { RemoveEquipmentModal } from '@/components/equipment/RemoveEquipmentModal'
import { ConditionBadge, EquipmentStatusBadge } from '@/components/equipment/EquipmentBadges'
import { apiErrorMessage } from '@/lib/api'
import { cn, equipmentImageUrls, formatDateTime } from '@/lib/utils'

const ISSUE_TYPES = [
  { value: 'DAMAGE', label: 'Damage' },
  { value: 'MISSING', label: 'Missing item' },
  { value: 'MALFUNCTION', label: 'Malfunction' },
  { value: 'MAINTENANCE', label: 'Maintenance required' },
]

export function EquipmentDetailPage() {
  const { id } = useParams()
  const equipmentId = Number(id)
  const { toast } = useToast()
  const { user, isStaff, isViewOnly } = useAuth()
  const { data: item, isLoading, isError, refetch } = useEquipmentItem(equipmentId)
  const { data: history } = useEquipmentHistory(equipmentId, Boolean(user))
  const { data: categories } = useEquipmentCategories()
  const reportIssue = useReportEquipmentIssue(equipmentId)
  const editIssue = useEditEquipmentIssue(equipmentId)
  const updateEquipment = useUpdateEquipment(equipmentId)
  const setMaintenance = useSetEquipmentMaintenance(equipmentId)
  const restoreEquipment = useRestoreEquipment(equipmentId)
  const saveGallery = useSaveEquipmentGallery()

  const [issueOpen, setIssueOpen] = useState(false)
  const [issueType, setIssueType] = useState('DAMAGE')
  const [description, setDescription] = useState('')
  const [photo, setPhoto] = useState<File | null>(null)
  /** Blocks a second submit that lands before the button re-renders disabled. */
  const submittingIssue = useRef(false)

  const [editOpen, setEditOpen] = useState(false)
  const [maintenanceOpen, setMaintenanceOpen] = useState(false)
  const [removeOpen, setRemoveOpen] = useState(false)
  /** Index of the image opened in the lightbox, or null when it is closed. */
  const [viewerIndex, setViewerIndex] = useState<number | null>(null)

  if (isLoading || !item) {
    if (isError && !isLoading) {
      return (
        <EmptyState
          title="This equipment isn't saved for offline use"
          description="It will be available after you open it once with a connection to GSU RESERVE."
          action={<Button onClick={() => void refetch()}>Try again</Button>}
        />
      )
    }
    return (
      <div className="space-y-6">
        <Skeleton className="h-10 w-1/3" />
        <div className="grid gap-6 lg:grid-cols-3">
          <Skeleton className="h-72 lg:col-span-2" />
          <Skeleton className="h-72" />
        </div>
      </div>
    )
  }

  const currentItem = item
  const availability = item.availability
  // The caller's own open report for this item, supplied by the backend so the
  // page can switch "Report an issue" to "Edit my report" without any
  // client-side ownership guessing.
  const myReport = item.my_open_report ?? null

  // Reservation usage only shows completed reservations. The backend already
  // returns rows newest-first, but re-sort defensively by reservation date and
  // take the three most recent so the section is correct regardless of order.
  const recentCompleted = [...(history ?? [])]
    .filter((row) => row.status === 'COMPLETED')
    .sort((a, b) => (a.date === b.date ? 0 : a.date < b.date ? 1 : -1))
    .slice(0, 3)

  /**
   * Open the issue modal, prefilled with the caller's existing OPEN report when
   * there is one. With an open report the page edits that record instead of
   * filing a second one, so the requester's only options are "edit" or "do
   * nothing" — mirroring the backend's one-open-report-per-item rule.
   */
  function openIssueModal() {
    setIssueType(myReport ? myReport.issue_type : 'DAMAGE')
    setDescription(myReport ? myReport.description : '')
    setPhoto(null)
    setIssueOpen(true)
  }

  function submitIssue() {
    // A fast double-click can fire twice before the loading state disables the
    // button, so ignore any submit while one is already in flight. The backend
    // locks the equipment row as a second line of defence.
    if (submittingIssue.current) return
    submittingIssue.current = true

    const form = new FormData()
    form.append('issue_type', issueType)
    form.append('description', description)
    if (photo) form.append('photo', photo)

    const onSuccess = () => {
      toast(myReport ? 'Report updated.' : 'Issue reported to the maintenance queue.')
      setIssueOpen(false)
      setDescription('')
      setPhoto(null)
    }
    // Show the backend's validation message when there is one instead of
    // masking every failure behind a generic notice. Exactly one toast is shown
    // per submission, success or failure.
    const onError = (error: unknown) =>
      toast(
        apiErrorMessage(
          error,
          myReport ? 'Unable to update the report.' : 'Unable to report the issue.',
        ),
        'error',
      )
    const onSettled = () => {
      submittingIssue.current = false
    }

    if (myReport) {
      // Update the existing row; no new report record is created.
      editIssue.mutate(
        { recordId: myReport.id, payload: form },
        { onSuccess, onError, onSettled },
      )
      return
    }

    // Creating: the equipment is the one being viewed; the backend still rejects
    // this if an open report already exists (e.g. a stale page).
    form.append('equipment', String(currentItem.id))
    form.append('quantity', '1')
    reportIssue.mutate(form, { onSuccess, onError, onSettled })
  }

  return (
    <div>
      <Link
        to="/equipment"
        className="inline-flex items-center gap-1.5 text-sm font-medium text-body transition-colors hover:text-ink"
      >
        <ArrowLeft className="size-4" /> Equipment inventory
      </Link>

      {/* Header */}
      <div className="mt-4 flex flex-col gap-4 lg:flex-row lg:items-start lg:justify-between">
        <div>
          <div className="flex flex-wrap items-center gap-2">
            {isStaff && (
              <p className="text-[11px] font-semibold uppercase tracking-[0.14em] text-muted">
                {item.asset_code ? `Asset ${item.asset_code}` : `Equipment #${item.id}`}
              </p>
            )}
            <EquipmentStatusBadge item={item} />
            {isStaff && <ConditionBadge condition={item.condition} />}
            {!item.is_active && <Badge tone="gray">Archived</Badge>}
          </div>
          <h1 className="mt-1.5 text-3xl font-semibold tracking-tight text-ink sm:text-[32px]">
            {item.name}
          </h1>
          <p className="mt-1 text-[15px] text-body">
            {isStaff ? `${item.category.name} · ${item.storage_location || 'No storage location set'}` : item.category.name}
          </p>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          {isStaff && !isViewOnly && (
            <>
              <Button
                variant="outline"
                icon={<Pencil className="size-4" />}
                onClick={() => setEditOpen(true)}
              >
                Edit
              </Button>
              {item.is_active ? (
                <>
                  <Button
                    variant="outline"
                    icon={<Wrench className="size-4" />}
                    onClick={() => setMaintenanceOpen(true)}
                  >
                    Mark maintenance
                  </Button>
                  <Button
                    variant="outline"
                    icon={<Trash2 className="size-4" />}
                    onClick={() => setRemoveOpen(true)}
                  >
                    Archive / Delete
                  </Button>
                </>
              ) : (
                <Button
                  icon={<RotateCcw className="size-4" />}
                  onClick={() =>
                    restoreEquipment.mutate(undefined, {
                      onSuccess: () => toast(`${item.name} restored to the active inventory.`),
                      onError: () => toast('Unable to restore this equipment.', 'error'),
                    })
                  }
                >
                  Restore to inventory
                </Button>
              )}
            </>
          )}
          {user && !isViewOnly && (
            <Button
              icon={
                myReport ? <Pencil className="size-4" /> : <TriangleAlert className="size-4" />
              }
              onClick={openIssueModal}
            >
              {myReport ? 'Edit my report' : 'Report an issue'}
            </Button>
          )}
        </div>
      </div>

      {/* Stats */}
      <div className={`mt-8 grid grid-cols-2 gap-4 ${isStaff ? 'lg:grid-cols-4' : 'lg:grid-cols-2'}`}>
        <StatBox label={`Total quantity (${item.unit})`} value={item.total_quantity} />
        <StatBox label="Available" value={availability.available} tone="text-status-available" />
        {isStaff && <>
          <StatBox label="Reserved" value={availability.reserved ?? 0} tone="text-status-approved" />
          <StatBox
            label="Under maintenance"
            value={availability.under_maintenance ?? 0}
            tone="text-status-maintenance"
          />
        </>}
      </div>

      {/* Maintenance warning */}
      {item.status === 'MAINTENANCE' && (
        <div className="mt-6 flex items-start gap-2.5 rounded-xl border border-status-maintenance/25 bg-status-maintenance-bg px-4 py-3 text-sm text-status-maintenance">
          <Wrench className="mt-0.5 size-4 shrink-0" aria-hidden />
          <p>
            <span className="font-semibold">Under maintenance.</span> This equipment cannot be
            reserved until the maintenance records are resolved.
          </p>
        </div>
      )}

      {/* Existing open report -------------------------------------------------
          Shown instead of offering another submission, so the requester can
          see what they already reported and choose to edit it or leave it be. */}
      {myReport && (
        <Card className="mt-6">
          <CardHeader
            title="Your open report"
            description="You have already reported this equipment. Edit this report instead of filing another."
            action={
              <Button
                variant="outline"
                icon={<Pencil className="size-4" />}
                onClick={openIssueModal}
              >
                Edit my report
              </Button>
            }
          />
          <div className="mt-4 space-y-3">
            <div className="flex flex-wrap items-center gap-2">
              <Badge tone="amber">{myReport.issue_type_label}</Badge>
              <Badge tone={myReport.status === 'OPEN' ? 'orange' : 'teal'}>
                {myReport.status_label}
              </Badge>
              <span className="text-xs text-muted">
                Filed {formatDateTime(myReport.created_at)}
              </span>
            </div>
            <p className="text-sm leading-relaxed text-body">
              {myReport.description || 'No description was provided.'}
            </p>
            {myReport.photo && (
              <a
                href={myReport.photo}
                target="_blank"
                rel="noreferrer"
                className="inline-block text-sm font-medium text-brand hover:underline"
              >
                View attached photo
              </a>
            )}
            <p className="text-xs text-muted">
              Report #{myReport.id} · Submitted by you. Saving changes updates this
              report — it does not create a new request.
            </p>
          </div>
        </Card>
      )}

      <div className="mt-6 grid gap-6 lg:grid-cols-3">
        <div className="space-y-6 lg:col-span-2">
          {/* Inspection guidance */}
          <Card>
            <CardHeader
              title="Inspection"
              description="GSU staff record the state of this equipment before and after every use."
            />
            <div className="mt-4 grid gap-4 sm:grid-cols-2">
              <div className="rounded-xl border border-line p-4">
                <p className="flex items-center gap-2 text-sm font-semibold text-ink">
                  <ShieldCheck className="size-4 text-status-available" aria-hidden />
                  Before-use inspection
                </p>
                <p className="mt-1.5 text-[13px] leading-relaxed text-body">
                  Verify the item is present, functional, and in the recorded condition before
                  handing it to the requester.
                </p>
              </div>
              <div className="rounded-xl border border-line p-4">
                <p className="flex items-center gap-2 text-sm font-semibold text-ink">
                  <ShieldCheck className="size-4 text-status-approved" aria-hidden />
                  After-use inspection
                </p>
                <p className="mt-1.5 text-[13px] leading-relaxed text-body">
                  Inspect on return, confirm quantity, and report damage, missing items, or
                  malfunctions through the check-out flow.
                </p>
              </div>
            </div>
          </Card>

          {/* Usage history */}
          {user && <Card>
            <CardHeader
              title="Reservation usage"
              description="The three most recent completed reservations that used this equipment"
            />
            {recentCompleted.length === 0 ? (
              <EmptyState
                icon={<History className="size-5" />}
                title="No completed reservations"
                description="No completed reservations for this equipment yet."
              />
            ) : (
              <div className="mt-4">
                <table className="hidden w-full sm:table">
                  <thead>
                    <tr className="border-b border-line text-left text-[11px] font-semibold uppercase tracking-[0.1em] text-muted">
                      {/* <th className="py-2.5 pr-4">Reservation</th> */}
                      <th className="px-4 py-2.5">Organization</th>
                      <th className="px-4 py-2.5">Date</th>
                      <th className="px-4 py-2.5">Quantity</th>
                      <th className="px-4 py-2.5">Status</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-line">
                    {recentCompleted.map((row) => (
                      <tr key={`${row.reservation}-${row.quantity}`} className="text-sm">
                        {/* <td className="py-3 pr-4">
                          <Link
                            to={`/reservations/${row.reservation}`}
                            className="font-medium text-ink hover:text-brand"
                          >
                            {row.reservation_id}
                          </Link>
                        </td> */}
                        <td className="px-4 py-3 text-body">{row.organization_name || '—'}</td>
                        <td className="px-4 py-3 tabular-nums text-body">
                          {format(new Date(`${row.date}T00:00:00`), 'MMM d, yyyy')}
                        </td>
                        <td className="px-4 py-3 tabular-nums text-body">
                          {row.quantity} {row.quantity > 1 ? 'units' : 'unit'}
                        </td>
                        <td className="px-4 py-3">
                          <Badge tone="teal">{row.status_label}</Badge>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
                <ul className="divide-y divide-line sm:hidden">
                  {recentCompleted.map((row) => (
                    <li key={`${row.reservation}-${row.quantity}`} className="py-3">
                      <Link
                        to={`/reservations/${row.reservation}`}
                        className="text-sm font-medium text-ink hover:text-brand"
                      >
                        {row.organization_name || row.reservation_id}
                      </Link>
                      <p className="mt-0.5 text-xs text-muted">
                        {row.reservation_id} · {format(new Date(`${row.date}T00:00:00`), 'MMM d, yyyy')} ·{' '}
                        {row.quantity} {row.quantity > 1 ? 'units' : 'unit'}
                      </p>
                      <div className="mt-1.5">
                        <Badge tone="teal">{row.status_label}</Badge>
                      </div>
                    </li>
                  ))}
                </ul>
              </div>
            )}
          </Card>}
        </div>

        {/* Right column */}
        <div className="space-y-6">
          <Card>
            <CardHeader title="Details" />
            <div className="mt-4">
              <EquipmentCarousel
                images={equipmentImageUrls(item)}
                alt={item.name}
                onOpenImage={(index) => setViewerIndex(index)}
              />
            </div>
            <dl className="mt-4 space-y-3 text-sm">
              <div className="flex justify-between gap-4">
                <dt className="text-muted">Category</dt>
                <dd className="font-medium text-ink">{item.category.name}</dd>
              </div>
              <div className="flex justify-between gap-4">
                <dt className="text-muted">Status</dt>
                <dd className="font-medium text-ink">{item.status_label}</dd>
              </div>
              {isStaff && <div className="flex justify-between gap-4">
                <dt className="text-muted">Condition</dt>
                <dd className="font-medium text-ink">{item.condition_label}</dd>
              </div>}
              <div className="flex justify-between gap-4">
                <dt className="text-muted">Unit</dt>
                <dd className="font-medium text-ink">{item.unit}</dd>
              </div>
              {isStaff && <div className="flex justify-between gap-4">
                <dt className="text-muted">Asset code</dt>
                <dd className="font-medium text-ink">{item.asset_code || '—'}</dd>
              </div>}
              {isStaff && <div className="flex justify-between gap-4">
                <dt className="text-muted">Storage</dt>
                <dd className="text-right font-medium text-ink">{item.storage_location || '—'}</dd>
              </div>}
              {isStaff && <div className="flex justify-between gap-4">
                <dt className="text-muted">Open issues</dt>
                <dd className="font-medium text-ink">{item.open_maintenance ?? 0}</dd>
              </div>}
              {isStaff && <div className="flex justify-between gap-4">
                <dt className="text-muted">Updated</dt>
                <dd className="font-medium text-ink">{formatDateTime(item.updated_at)}</dd>
              </div>}
            </dl>
            {item.description && (
              <div className="mt-4 border-t border-line pt-4">
                <p className="text-[13px] font-semibold uppercase tracking-[0.1em] text-muted">
                  Description
                </p>
                <p className="mt-1.5 text-sm leading-relaxed text-body">{item.description}</p>
              </div>
            )}
            {isStaff && item.notes && (
              <div className="mt-4 border-t border-line pt-4">
                <p className="text-[13px] font-semibold uppercase tracking-[0.1em] text-muted">Notes</p>
                <p className="mt-1.5 text-sm leading-relaxed text-body">{item.notes}</p>
              </div>
            )}
          </Card>
        </div>
      </div>

      {/* Report issue modal */}
      <Modal
        open={issueOpen}
        onClose={() => setIssueOpen(false)}
        title={myReport ? 'Edit your report' : 'Report equipment issue'}
        description={
          myReport
            ? `Update your open report for ${item.name}. This edits the existing report; it does not create a new request.`
            : `Report damage, missing items, or malfunctions for ${item.name}.`
        }
        footer={
          <>
            <Button variant="ghost" onClick={() => setIssueOpen(false)}>
              Cancel
            </Button>
            <Button
              onClick={submitIssue}
              loading={reportIssue.isPending || editIssue.isPending}
            >
              {myReport ? 'Save changes' : 'Submit report'}
            </Button>
          </>
        }
      >
        <div className="space-y-4">
          <Field label="Issue type" htmlFor="equipment-issue-type">
            <Select
              id="equipment-issue-type"
              value={issueType}
              onChange={(event) => setIssueType(event.target.value)}
            >
              {ISSUE_TYPES.map((type) => (
                <option key={type.value} value={type.value}>
                  {type.label}
                </option>
              ))}
            </Select>
          </Field>
          <Field label="Description" htmlFor="equipment-issue-description">
            <Textarea
              id="equipment-issue-description"
              value={description}
              onChange={(event) => setDescription(event.target.value)}
              placeholder="Describe the issue and when it was noticed…"
            />
          </Field>
          <Field
            label={myReport ? 'Replace photo (optional)' : 'Photo (optional)'}
            htmlFor="equipment-issue-photo"
          >
            {myReport?.photo && (
              <p className="mb-2 text-xs text-muted">
                A photo is already attached —{' '}
                <a
                  href={myReport.photo}
                  target="_blank"
                  rel="noreferrer"
                  className="font-medium text-brand hover:underline"
                >
                  view the current photo
                </a>
                . Choose a file below to replace it, or leave it unchanged.
              </p>
            )}
            <input
              id="equipment-issue-photo"
              type="file"
              accept="image/*"
              onChange={(event) => setPhoto(event.target.files?.[0] ?? null)}
              className="block w-full text-sm text-body file:mr-3 file:rounded-lg file:border-0 file:bg-brand-soft file:px-3 file:py-2 file:text-sm file:font-medium file:text-brand hover:file:bg-brand-faint"
            />
          </Field>
        </div>
      </Modal>

      {/* Image lightbox */}
      <EquipmentImageViewer
        equipment={viewerIndex == null ? null : item}
        images={equipmentImageUrls(item)}
        initialIndex={viewerIndex ?? 0}
        onClose={() => setViewerIndex(null)}
      />

      {/* Edit modal */}
      <EquipmentFormModal
        open={editOpen}
        onClose={() => setEditOpen(false)}
        equipment={item}
        categories={categories ?? []}
        onSubmit={(payload) =>
          updateEquipment.mutateAsync(payload).then((saved) => {
            toast(`${item.name} updated.`)
            return saved
          })
        }
        onSaveGallery={(id, change) => saveGallery(id, change)}
      />

      {/* Maintenance modal */}
      {maintenanceOpen && (
        <MaintenanceModal
          equipment={item}
          onClose={() => setMaintenanceOpen(false)}
          onSubmit={(payload) =>
            setMaintenance.mutateAsync(payload).then(() => {
              toast(`${payload.quantity} unit${payload.quantity > 1 ? 's' : ''} marked under maintenance.`)
            })
          }
        />
      )}

      {/* Remove modal */}
      {removeOpen && <RemoveEquipmentModal equipment={item} onClose={() => setRemoveOpen(false)} />}
    </div>
  )
}

function StatBox({ label, value, tone }: { label: string; value: number; tone?: string }) {
  return (
    <div className="card p-4">
      <p className={cn('text-2xl font-semibold leading-none tabular-nums', tone ?? 'text-ink')}>{value}</p>
      <p className="mt-1.5 text-[13px] text-muted">{label}</p>
    </div>
  )
}
