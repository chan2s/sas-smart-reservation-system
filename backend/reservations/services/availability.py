"""Availability engine.

Given a facility, date, time window, and requested equipment quantities, this
module reports exactly what is available, what conflicts exist, and proposes
alternative time slots that satisfy every requested resource.
"""

from __future__ import annotations

from datetime import date as date_cls
from datetime import datetime, time as time_cls, timedelta

from django.db.models import Sum

from equipment.models import Equipment, FacilityResource, MaintenanceRecord
from equipment.services import configured_builtin_tokens_for_facility, facility_has_resources, facility_resource_limits
from facilities.models import Facility, OperatingHour
from reservations.models import Reservation


#: System-wide earliest bookable start time. A reservation may never begin
#: before 8:00 AM, regardless of how early a facility opens. Enforced by the
#: reservation serializers and mirrored by the frontend time selector.
EARLIEST_START_TIME = time_cls(8, 0)


# ---------------------------------------------------------------------------
# Queries
# ---------------------------------------------------------------------------

def overlapping_reservations(facility_id, target_date, start, end, exclude_id=None):
    """Approved reservations overlapping [start, end) on target_date."""
    qs = Reservation.objects.filter(
        facility_id=facility_id,
        date=target_date,
        status__in=Reservation.AVAILABILITY_BLOCKING_STATUSES,
        start_time__lt=end,
        end_time__gt=start,
    )
    if exclude_id:
        qs = qs.exclude(pk=exclude_id)
    return qs


def reserved_quantities(target_date, start, end, exclude_id=None) -> dict:
    """equipment_id -> quantity committed by overlapping approved reservations.

    When ``target_date`` (or start/end) is ``None`` the corresponding filter is
    skipped, returning quantities reserved across all windows.
    """
    qs = Reservation.objects.filter(status__in=Reservation.AVAILABILITY_BLOCKING_STATUSES)
    if target_date is not None:
        qs = qs.filter(date=target_date)
    if start is not None and end is not None:
        qs = qs.filter(start_time__lt=end, end_time__gt=start)
    if exclude_id:
        qs = qs.exclude(pk=exclude_id)
    rows = qs.values("items__equipment_id").annotate(total=Sum("items__quantity"))
    return {row["items__equipment_id"]: row["total"] for row in rows}


def maintenance_quantities() -> dict:
    """equipment_id -> quantity under open maintenance."""
    rows = (
        MaintenanceRecord.objects.filter(status=MaintenanceRecord.Status.OPEN)
        .values("equipment_id")
        .annotate(total=Sum("quantity"))
    )
    return {row["equipment_id"]: row["total"] for row in rows}


def operating_hour_for(facility, target_date):
    try:
        return facility.operating_hours.get(day_of_week=target_date.weekday())
    except OperatingHour.DoesNotExist:
        return None


def equipment_availability_map(target_date, start, end, exclude_id=None, facility_id=None) -> dict:
    """id -> {total, reserved, under_maintenance, available} for every active item.

    Items whose status is not AVAILABLE (e.g. under maintenance, retired) or
    that are archived report ``available = 0`` so they can never be reserved,
    while still being visible to the availability report.

    When ``facility_id`` names a facility that has resource assignments
    configured, availability is capped by that facility's own inventory (the
    resource may be dedicated to the facility) and equipment not assigned to
    the facility reports ``available = 0``. Facilities with no assignments
    keep the global behavior unchanged.
    """
    reserved = reserved_quantities(target_date, start, end, exclude_id)
    maintenance = maintenance_quantities()
    fixed_assignments = list(
        FacilityResource.objects.filter(
            allocation_type=FacilityResource.AllocationType.FIXED,
            equipment__is_active=True,
        ).select_related("equipment")
    )
    fixed_by_equipment = {}
    for assignment in fixed_assignments:
        fixed_by_equipment.setdefault(assignment.equipment_id, []).append(assignment)
    has_facility_resources = bool(facility_id) and facility_has_resources(facility_id)
    limits = facility_resource_limits(facility_id) if has_facility_resources else {}
    result = {}
    for eq in Equipment.objects.filter(is_active=True).only(
        "id", "name", "total_quantity", "condition", "status"
    ):
        fixed_rows = fixed_by_equipment.get(eq.id, [])
        # A fixed installation is not checked out to each event. Its old
        # reservation items remain historical records but consume no quantity.
        reserved_qty = 0 if fixed_rows else reserved.get(eq.id, 0)
        maint_qty = maintenance.get(eq.id, 0)
        if eq.status != Equipment.Status.AVAILABLE:
            available_qty = 0
        elif fixed_rows:
            if facility_id:
                local_fixed_rows = [
                    row for row in fixed_rows if row.facility_id == facility_id
                ]
                if not local_fixed_rows:
                    # An assignment elsewhere identifies a permanently
                    # installed item; a duplicate legacy assignment cannot
                    # make it available at another facility.
                    fixed_limit = 0
                else:
                    fixed_limit = sum(
                        row.effective_quantity
                        for row in local_fixed_rows
                        if row.is_active
                        and row.status == FacilityResource.Status.AVAILABLE
                    )
            else:
                fixed_limit = sum(
                    row.effective_quantity
                    for row in fixed_rows
                    if row.is_active
                    and row.status == FacilityResource.Status.AVAILABLE
                )
            available_qty = max(
                min(eq.total_quantity, fixed_limit) - maint_qty,
                0,
            )
        elif has_facility_resources and eq.id not in limits:
            # Not a resource of this facility.
            available_qty = 0
        else:
            available_qty = max(eq.total_quantity - reserved_qty - maint_qty, 0)
            if has_facility_resources:
                available_qty = min(available_qty, limits.get(eq.id, 0))
        result[eq.id] = {
            "total": eq.total_quantity,
            "reserved": reserved_qty,
            "under_maintenance": maint_qty,
            "available": available_qty,
        }
    return result


# ---------------------------------------------------------------------------
# Core check
# ---------------------------------------------------------------------------

def check_availability(facility_id, target_date, start, end, items=None, exclude_id=None) -> dict:
    """Analyse a proposed reservation window.

    ``items`` is a list of ``{"equipment_id": int, "quantity": int}``.
    Returns a structured availability report (see ``availability_report``).
    """
    facility = Facility.objects.get(pk=facility_id)

    # Facility conflicts ----------------------------------------------------
    overlaps = list(
        overlapping_reservations(facility_id, target_date, start, end, exclude_id)
        .select_related("requester")
        .order_by("start_time")
    )
    facility_ok = (
        not overlaps
        and facility.is_active
        and facility.status == Facility.Status.OPERATIONAL
    )

    # Operating hours -------------------------------------------------------
    oh = operating_hour_for(facility, target_date)
    hours_ok = False
    if oh and not oh.is_closed:
        hours_ok = start >= oh.open_time and end <= oh.close_time

    # Equipment -------------------------------------------------------------
    av = equipment_availability_map(
        target_date, start, end, exclude_id, facility_id=facility_id
    )
    item_results = []
    for item in items or []:
        eq_id = int(item["equipment_id"])
        quantity = int(item.get("quantity", 1))
        info = av.get(eq_id)
        if info is None:
            item_results.append(
                {
                    "equipment_id": eq_id,
                    "name": None,
                    "category": None,
                    "requested": quantity,
                    "available": 0,
                    "status": "UNAVAILABLE",
                    "message": "Equipment record not found or inactive.",
                }
            )
            continue
        eq = Equipment.objects.filter(pk=eq_id).first()
        # A configured built-in amenity must not be requested as extra equipment.
        # Built-in amenities derive from the facility's own equipment
        # configuration, so they are not part of the extra equipment a requester
        # can add.
        if items is not None:
            configured = configured_builtin_tokens_for_facility(facility_id)
            try:
                built_in_token = next(
                    token
                    for token in configured
                    if eq
                    and " ".join(eq.name.lower().split()).endswith(
                        " "
                        + " ".join(
                            token.strip().lower().replace("_", " ").split()
                        )
                    )
                    or eq
                    and " ".join(eq.name.lower().split())
                    == " ".join(token.strip().lower().replace("_", " ").split())
                )
            except StopIteration:
                built_in_token = None
        else:
            built_in_token = None

        if built_in_token:
            item_results.append(
                {
                    "equipment_id": eq_id,
                    "name": eq.name if eq else None,
                    "category": eq.category.name if eq else None,
                    "requested": quantity,
                    "available": 0,
                    "status": "UNAVAILABLE",
                    "message": (
                        f"{eq.name} is already included as a built-in amenity at this "
                        f"facility. It is not available as extra equipment."
                    ),
                }
            )
            continue

        if quantity <= info["available"]:
            status = "AVAILABLE"
            message = ""
        elif info["available"] > 0:
            status = "PARTIAL"
            message = (
                f"Only {info['available']} {eq.name} available. "
                f"You requested {quantity}."
            )
        else:
            status = "UNAVAILABLE"
            message = (
                f"No {eq.name} available at this time. You requested {quantity}."
            )
        item_results.append(
            {
                "equipment_id": eq_id,
                "name": eq.name if eq else None,
                "category": eq.category.name if eq else None,
                "requested": quantity,
                "available": info["available"],
                "total": info["total"],
                "status": status,
                "message": message,
            }
        )

    problems = []
    if not facility_ok:
        if overlaps:
            problems.append(
                {
                    "type": "facility",
                    "message": (
                        f"The {facility.name} is already reserved during this time."
                    ),
                }
            )
        elif not facility.is_active:
            problems.append(
                {
                    "type": "facility",
                    "message": (
                        f"The {facility.name} is not available for reservation. "
                        "It may have been disabled or archived by the GSU Office."
                    ),
                }
            )
        else:
            problems.append(
                {
                    "type": "facility",
                    "message": f"The {facility.name} is currently under maintenance.",
                }
            )
    if not hours_ok:
        problems.append(
            {
                "type": "hours",
                "message": (
                    "The requested time is outside the facility's operating hours."
                    if oh
                    else "The facility has no operating hours configured for this day."
                ),
            }
        )
    for res in item_results:
        if res["status"] in ("PARTIAL", "UNAVAILABLE"):
            problems.append({"type": "equipment", "message": res["message"]})

    overall_ok = not problems

    return availability_report(
        facility=facility,
        target_date=target_date,
        start=start,
        end=end,
        overlaps=overlaps,
        hours_ok=hours_ok,
        operating_hour=oh,
        item_results=item_results,
        overall_ok=overall_ok,
        problems=problems,
    )


def availability_report(
    facility,
    target_date,
    start,
    end,
    overlaps,
    hours_ok,
    operating_hour,
    item_results,
    overall_ok,
    problems,
) -> dict:
    return {
        "facility": {
            "id": facility.id,
            "name": facility.name,
            "status": facility.status,
            "available": overall_ok
            and not overlaps
            and facility.status == Facility.Status.OPERATIONAL,
            "operating_hours": {
                "open": operating_hour.open_time.strftime("%H:%M") if operating_hour and not operating_hour.is_closed else None,
                "close": operating_hour.close_time.strftime("%H:%M") if operating_hour and not operating_hour.is_closed else None,
                "within_hours": hours_ok,
            }
            if operating_hour
            else None,
            "conflicts": [
                {
                    "reservation_id": r.reservation_id,
                    "event_name": r.event_name,
                    "start_time": r.start_time.strftime("%H:%M"),
                    "end_time": r.end_time.strftime("%H:%M"),
                    "status": r.status,
                    # External reservations have no requester account.
                    "requester": r.requester_display_name,
                }
                for r in overlaps
            ],
        },
        "items": item_results,
        "problems": problems,
        "overall": {
            "ok": overall_ok,
            "message": "" if overall_ok else "Resource conflict detected",
        },
        "requested": {
            "date": target_date.isoformat(),
            "start_time": start.strftime("%H:%M"),
            "end_time": end.strftime("%H:%M"),
        },
    }


# ---------------------------------------------------------------------------
# Alternative scheduling
# ---------------------------------------------------------------------------

def find_alternatives(
    facility_id,
    target_date,
    start,
    end,
    items=None,
    days=14,
    limit=3,
    buffer_minutes=30,
    exclude_id=None,
):
    """Propose up to ``limit`` fully-available time slots.

    Candidates are generated from the facility's opening time and from just
    after each approved reservation ends, which yields realistic adjacent
    slots. A buffer is applied between consecutive reservations. When
    ``exclude_id`` is given (the owner revising their own pending
    reservation), that reservation is skipped both as a candidate source and
    during each candidate's availability check, so the reservation's own
    current slot never blocks the proposals.
    """
    facility = Facility.objects.get(pk=facility_id)
    duration = datetime.combine(target_date, end) - datetime.combine(target_date, start)
    items = items or []
    results = []

    for offset in range(0, days):
        day = target_date + timedelta(days=offset)
        oh = operating_hour_for(facility, day)
        if oh is None or oh.is_closed:
            continue

        # An opening time before the system-wide earliest booking time cannot
        # be proposed. Start at the first actually reservable time instead of
        # dropping the day's only candidate and returning no alternatives.
        candidates = [max(oh.open_time, EARLIEST_START_TIME)]
        existing = list(
            Reservation.objects.filter(
                facility=facility,
                date=day,
                status__in=Reservation.AVAILABILITY_BLOCKING_STATUSES,
            )
            .exclude(pk=exclude_id)
            .order_by("start_time")
        )
        for r in existing:
            candidate = (
                datetime.combine(day, r.end_time) + timedelta(minutes=buffer_minutes)
            ).time()
            candidates.append(candidate)

        seen = set()
        for candidate in sorted(set(candidates)):
            if candidate in seen:
                continue
            seen.add(candidate)
            # Never propose a slot before the system-wide 8:00 AM minimum —
            # it would be rejected on submit anyway.
            if candidate < EARLIEST_START_TIME:
                continue
            candidate_end = (
                datetime.combine(day, candidate) + duration
            ).time()
            if candidate_end > oh.close_time:
                continue
            if day == target_date and candidate == start and candidate_end == end:
                continue

            report = check_availability(
                facility_id, day, candidate, candidate_end, items, exclude_id=exclude_id
            )
            if report["overall"]["ok"]:
                results.append(
                    {
                        "date": day.isoformat(),
                        "start_time": candidate.strftime("%H:%M"),
                        "end_time": candidate_end.strftime("%H:%M"),
                        "duration": str(duration),
                    }
                )
                if len(results) >= limit:
                    return results
    return results
