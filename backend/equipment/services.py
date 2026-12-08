from datetime import date as date_cls

from django.db.models import Sum
from django.utils import timezone

from reservations.models import Reservation

from .models import Equipment, FacilityResource, MaintenanceRecord


def _open_maintenance_quantities() -> dict:
    """equipment_id -> quantity currently under open maintenance."""
    qs = (
        MaintenanceRecord.objects.filter(status=MaintenanceRecord.Status.OPEN)
        .values("equipment_id")
        .annotate(total=Sum("quantity"))
    )
    return {row["equipment_id"]: row["total"] for row in qs}


def _reserved_quantities(date_str=None, start=None, end=None, exclude_reservation_id=None, include_all_dates=False) -> dict:
    """equipment_id -> quantity committed by approved reservations on the window.

    Without date/time parameters:
    - If ``include_all_dates=False`` (default): only today's approved reservations are
      counted. This is for the at-a-glance inventory view, where summing across
      non-overlapping future dates would produce impossible totals.
    - If ``include_all_dates=True``: all approved reservations across all dates
      are counted. This is for validation contexts (e.g. preventing inventory
      reduction below committed quantities).

    For a specific date/time window, only reservations whose time range
    overlaps the window are counted. A date WITHOUT both times means the
    requester has selected the day but not the hours yet: the whole selected
    day is counted, so the answer always describes the date being reserved and
    never silently falls back to today's unrelated schedule.
    """
    items = Reservation.objects.exclude(status=Reservation.Status.REJECTED).exclude(
        status=Reservation.Status.CANCELLED
    )
    if exclude_reservation_id:
        items = items.exclude(pk=exclude_reservation_id)
    if date_str:
        try:
            target = date_cls.fromisoformat(date_str)
        except (TypeError, ValueError):
            return {}
        items = items.filter(
            date=target,
            status__in=Reservation.AVAILABILITY_BLOCKING_STATUSES,
        )
        if start and end:
            items = items.filter(start_time__lt=end, end_time__gt=start)
    else:
        if include_all_dates:
            items = items.filter(status__in=Reservation.AVAILABILITY_BLOCKING_STATUSES)
        else:
            # At-a-glance: count today's approved reservations only.
            # Future reservations don't reduce current availability — items
            # are returned after each event, so they can be re-reserved.
            today = timezone.localdate()
            items = items.filter(
                date=today,
                status__in=Reservation.AVAILABILITY_BLOCKING_STATUSES,
            )
    rows = items.values("items__equipment_id").annotate(total=Sum("items__quantity"))
    return {row["items__equipment_id"]: row["total"] for row in rows}


def facility_has_resources(facility_id) -> bool:
    """True when the facility has any active resource assignment.

    When false the facility keeps the legacy global-equipment behavior.
    """
    if not facility_id:
        return False
    return FacilityResource.objects.filter(
        facility_id=facility_id, is_active=True, equipment__is_active=True
    ).exists()


def facility_resource_equipment_ids(facility_id) -> set:
    """Ids of equipment assigned (and active) at a facility.

    Empty when the facility has no assignments configured — callers treat an
    empty set as "no restriction" via :func:`facility_has_resources`.
    """
    if not facility_id:
        return set()
    return set(
        FacilityResource.objects.filter(facility_id=facility_id, is_active=True, equipment__is_active=True)
        .values_list("equipment_id", flat=True)
    )


def facility_resource_limits(facility_id) -> dict:
    """equipment_id -> units available at the facility (from active rows).

    Only resources whose facility status is AVAILABLE contribute a limit; the
    others are treated as fully out of service at that facility.
    """
    if not facility_id:
        return {}
    rows = FacilityResource.objects.filter(
        facility_id=facility_id, is_active=True, equipment__is_active=True
    ).select_related("equipment")
    limits = {}
    for row in rows:
        limits[row.equipment_id] = (
            row.effective_quantity
            if row.status == FacilityResource.Status.AVAILABLE
            else 0
        )
    return limits


def configured_builtin_tokens_for_facility_cached(facility_id: int) -> set[str]:
    """Compatibility alias that reflects current resource assignments."""
    return configured_builtin_tokens_for_facility(facility_id)

#: Allow the helper to be toggled off during tests that exercise the older
#: global-equipment behavior before any facility resource is configured.
_configured_builtin_enabled = True


def configured_builtin_tokens_for_facility(facility_id: int) -> set[str]:
    """Tokens from ``Facility.built_ins`` that map to an active facility resource.

    These are the built-in amenities whose existence is backed by a real
    ``FacilityResource`` row. A ``built_ins`` token without a matching active
    resource is still stored on the facility, but it is not an effective

    built-in amenity for reservation purposes — it is a free-form facility
    attribute (kept for backward compatibility and for items that are physically
    installed but not tracked as reservable inventory).

    Only active resources whose ``status`` is AVAILABLE contribute a configured
    built-in amenity, because a resource that is under maintenance or otherwise
    unavailable is not effectively provided by the facility right now.
    """
    if not _configured_builtin_enabled or not facility_id:
        return set()
    if not facility_has_resources(facility_id):
        return set()
    from facilities.models import Facility

    facility = Facility.objects.filter(pk=facility_id).first()
    if not facility:
        return set()

    declared = set(facility.built_ins or ())
    if not declared:
        return set()

    # Map each configured equipment name to the tokens that should make it a
    # built-in amenity. Right now this is 1:1 (token == lowered equipment name),
    # but the mapping is explicit so the rule can be refined later without
    # touching callers.
    limits = facility_resource_limits(facility_id)
    configured: set[str] = set()
    if not limits:
        return configured

    for token in declared:
        normalized = token.strip().lower()
        if not normalized:
            continue
        # A token matches when it equals the equipment name (already
        # normalized) — the existing suggestion config already keys off the
        # same normalized tokens, so this keeps the two systems consistent.
        for eq_id, limit in limits.items():
            if limit <= 0:
                continue
            equipment = Equipment.objects.filter(pk=eq_id, is_active=True).first()
            if equipment is None:
                continue
            normalized_name = " ".join(equipment.name.lower().split())
            normalized_token = " ".join(normalized.replace("_", " ").split())
            # built_ins historically uses short labels ("chairs", "tables",
            # "sound_system") while inventory uses descriptive names such as
            # "Foldable Chairs" and "Training Tables".
            if normalized_name == normalized_token or normalized_name.endswith(
                f" {normalized_token}"
            ):
                configured.add(token)
                break
    return configured


def unassigned_equipment_for_facility(facility_id, items) -> list:
    """Selected items that do NOT belong to the facility.

    Returns a list of ``(equipment_id, name)``. The selection is only
    validated when the facility actually has assignments configured, so a
    facility that has not been set up keeps working with global equipment.
    """
    if not facility_has_resources(facility_id):
        return []
    allowed = facility_resource_equipment_ids(facility_id)
    unassigned = []
    for item in items or []:
        equipment_id = item.get("equipment_id")
        if not equipment_id or int(equipment_id) in allowed:
            continue
        equipment = Equipment.objects.filter(pk=equipment_id).first()
        unassigned.append((equipment_id, equipment.name if equipment else str(equipment_id)))
    return unassigned


def committed_quantity(equipment) -> int:
    """Units of ``equipment`` that are committed across all active reservations.

    Reserved by active reservations (all dates) plus units under open
    maintenance. This is the floor below which ``total_quantity`` must never
    be reduced, regardless of when the reservations are scheduled.
    
    Only counts non-returned reservation items (returned=False) to avoid
    double-counting completed/returned reservations.
    """
    is_fixed = FacilityResource.objects.filter(
        equipment_id=equipment.id,
        allocation_type=FacilityResource.AllocationType.FIXED,
    ).exists()
    reserved = (
        0
        if is_fixed
        else _reserved_quantities(include_all_dates=True).get(equipment.id, 0)
    )
    maintenance = _open_maintenance_quantities().get(equipment.id, 0)
    return reserved + maintenance


def equipment_availability(equipment, request=None):
    """Per-equipment availability dict shown in list/detail responses.

    ``available`` is schedule-aware: pass ``date``/``start``/``end`` query
    params to compute availability during a specific window.

    Without date params, the at-a-glance view reflects today's schedule. Future
    reservations on separate dates do not reduce today's available quantity.

    An item-level status of MAINTENANCE/UNAVAILABLE/RETIRED (or an archived
    item) takes the whole line out of service: available = 0 regardless of
    individual reservation quantities.
    """
    date_str = request.query_params.get("date") if request else None
    start = request.query_params.get("start") if request else None
    end = request.query_params.get("end") if request else None

    availability = _shared_equipment_availability(
        equipment,
        date_str=date_str,
        start=start,
        end=end,
    )
    maintenance = availability["under_maintenance"]
    reserved = availability["reserved"]
    available = availability["available"]

    # Derive a more meaningful status than just AVAILABLE/PARTIAL/UNAVAILABLE
    if not equipment.is_active:
        availability_status = "RETIRED"
    elif equipment.status == Equipment.Status.MAINTENANCE:
        availability_status = "UNDER_MAINTENANCE"
    elif equipment.status == Equipment.Status.UNAVAILABLE:
        availability_status = "UNAVAILABLE"
    elif equipment.status == Equipment.Status.RETIRED:
        availability_status = "RETIRED"
    elif available == 0:
        if maintenance > 0:
            availability_status = "UNDER_MAINTENANCE"
        elif reserved > 0:
            availability_status = "RESERVED"
        else:
            availability_status = "UNAVAILABLE"
    elif available < equipment.total_quantity:
        availability_status = "PARTIALLY_AVAILABLE"
    else:
        availability_status = "AVAILABLE"
    return {
        "total": equipment.total_quantity,
        "available": available,
        "reserved": reserved,
        "under_maintenance": maintenance,
        "status": availability_status,
    }


def facility_resource_availability(resource, date_str=None, start=None, end=None) -> dict:
    """Availability of one facility resource during a window.

    Caps the equipment's global availability by the facility's own assigned
    quantity, and takes the resource's facility status into account. Without a
    window this is an at-a-glance view (today's active reservations).
    """
    equipment = resource.equipment
    availability = _shared_equipment_availability(
        equipment,
        date_str=date_str,
        start=start,
        end=end,
        facility_id=resource.facility_id,
    )
    maintenance = availability["under_maintenance"]
    reserved = availability["reserved"]
    limit = (
        resource.effective_quantity
        if resource.status == FacilityResource.Status.AVAILABLE
        else 0
    )

    available = min(availability["available"], limit)

    total = min(equipment.total_quantity, limit) if limit else 0
    if available == 0:
        availability_status = "UNAVAILABLE"
    elif available < total:
        availability_status = "PARTIAL"
    else:
        availability_status = "AVAILABLE"

    return {
        "total": total,
        "available": available,
        "reserved": reserved,
        "under_maintenance": maintenance,
        "status": availability_status,
    }


def _shared_equipment_availability(
    equipment, *, date_str=None, start=None, end=None, facility_id=None
) -> dict:
    """Return the reservation engine's canonical availability snapshot.

    Equipment management and facility resource responses used to calculate
    reservation totals independently from the public reservation validator.
    Route all three through the reservation availability map so status policy,
    date/time overlap, and maintenance are applied identically.
    """
    try:
        target_date = date_cls.fromisoformat(date_str) if date_str else timezone.localdate()
    except (TypeError, ValueError):
        target_date = timezone.localdate()

    # Import lazily because the reservation engine itself uses facility limits
    # from this module while constructing its map.
    from reservations.services.availability import equipment_availability_map

    snapshot = equipment_availability_map(
        target_date,
        start,
        end,
        facility_id=facility_id,
    ).get(equipment.id)
    if snapshot is not None:
        return snapshot

    # Archived equipment is absent from the reservable map, but staff detail
    # pages can still inspect its history. Keep its status unavailable while
    # reporting the same window's reservation/maintenance totals.
    maintenance = _open_maintenance_quantities().get(equipment.id, 0)
    reserved = _reserved_quantities(date_str, start, end).get(equipment.id, 0)
    return {
        "total": equipment.total_quantity,
        "reserved": reserved,
        "under_maintenance": maintenance,
        "available": 0,
    }


def equipment_stats(request=None) -> dict:
    """Rollup counts for the equipment inventory header.

    Returns both record counts and physical unit counts so the frontend can
    display them with distinct terminology (e.g. "Equipment Types" vs
    "Total Units").

    Availability and reserved counts reflect today's schedule. Adding
    reservations from non-overlapping future dates together can exceed the
    physical inventory and incorrectly make every unit appear unavailable.
    For a particular reservation window, use the per-equipment availability
    endpoint with date/start/end params.
    """
    equipments = list(Equipment.objects.filter(is_active=True))
    # The equipment page is an at-a-glance view; share the same inventory,
    # fixed-installation, maintenance, and today's reservation rules as the
    # reservation availability engine.
    from reservations.services.availability import equipment_availability_map

    availability_map = equipment_availability_map(timezone.localdate(), None, None)

    equipment_types = len(equipments)
    total_units = sum(e.total_quantity for e in equipments)
    available_units = 0
    reserved_units = 0
    under_maintenance_units = 0
    unavailable_units = 0
    damaged_records = 0

    for e in equipments:
        snapshot = availability_map.get(e.id, {})
        maintenance = snapshot.get("under_maintenance", 0)
        reserved = snapshot.get("reserved", 0)

        # Capped reserved: cannot exceed total_quantity.
        reserved = min(reserved, e.total_quantity)
        reserved_units += reserved

        if e.status != Equipment.Status.AVAILABLE:
            # Item-level status takes the whole line out of service.
            if e.status == Equipment.Status.MAINTENANCE:
                under_maintenance_units += e.total_quantity
            else:
                # UNAVAILABLE or RETIRED
                unavailable_units += e.total_quantity
            continue

        under_maintenance_units += maintenance
        available = snapshot.get("available", 0)
        available_units += available

        if e.condition in (Equipment.Condition.POOR, Equipment.Condition.DAMAGED):
            damaged_records += 1

    return {
        "equipment_types": equipment_types,
        "total_units": total_units,
        "available_units": available_units,
        "reserved_units": reserved_units,
        "under_maintenance_units": under_maintenance_units,
        "unavailable_units": unavailable_units,
        "damaged_records": damaged_records,
    }


def _reservation_organization_name(reservation) -> str:
    """The organization name behind a reservation, or "" when none is known.

    Prefers the verified organization linked through the reservation's
    ``organization_ref`` relationship (the actual organization record) and
    falls back to the human-readable snapshot stored on the reservation
    itself. Never raises for a missing link, so a usage row always renders.
    """
    organization = reservation.organization_ref
    if organization is not None:
        name = organization.display_name or organization.organization_name
        if name:
            return name
    return reservation.organization or ""


def equipment_usage_history(equipment_id: int) -> list:
    """Reservation usage rows for the equipment detail page (most recent first).

    Rows carry the reservation's organization name (resolved through the
    organization relationship) instead of the event name, and are ordered by
    reservation date descending so callers can show the most recent first.
    """
    from reservations.models import ReservationItem

    rows = (
        ReservationItem.objects.filter(equipment_id=equipment_id)
        .select_related("reservation", "reservation__organization_ref")
        .order_by("-reservation__date", "-reservation__start_time")
    )
    return [
        {
            "reservation": item.reservation.id,
            "reservation_id": item.reservation.reservation_id,
            "organization_name": _reservation_organization_name(item.reservation),
            "event_name": item.reservation.event_name,
            "date": item.reservation.date.isoformat(),
            "quantity": item.quantity,
            "status": item.reservation.status,
            "status_label": item.reservation.get_status_display(),
        }
        for item in rows
    ]


def equipment_reservation_breakdown(equipment_id: int, date_str=None, start=None, end=None) -> list:
    """Reservation items contributing to the reserved quantity for an equipment.

    Returns only reservations that block availability (approved status) and
    whose quantities have not been fully returned. Each entry shows the
    reservation details needed for an administrator to understand what's
    committed.

    Without date params, returns ALL active reservations across all dates.
    With date params, returns only reservations overlapping that window.
    """
    from reservations.models import ReservationItem, Reservation

    # Get reservation items that are part of approved reservations
    # and not fully returned (returned=False means still committed)
    qs = (
        ReservationItem.objects.filter(equipment_id=equipment_id)
        .select_related(
            "reservation",
            "reservation__organization_ref",
        )
        .filter(
            reservation__status__in=Reservation.AVAILABILITY_BLOCKING_STATUSES,
            returned=False,
        )
    )

    # Apply date window if provided
    if date_str and start and end:
        try:
            target = date_cls.fromisoformat(date_str)
        except (TypeError, ValueError):
            return []
        qs = qs.filter(
            reservation__date=target,
            reservation__start_time__lt=end,
            reservation__end_time__gt=start,
        )

    items = qs.order_by("-reservation__date", "-reservation__start_time")

    return [
        {
            "reservation_id": item.reservation.reservation_id,
            "organization_name": _reservation_organization_name(item.reservation),
            "event_name": item.reservation.event_name,
            "date": item.reservation.date.isoformat(),
            "start_time": item.reservation.start_time.strftime("%H:%M") if item.reservation.start_time else "",
            "end_time": item.reservation.end_time.strftime("%H:%M") if item.reservation.end_time else "",
            "quantity": item.quantity,
            "status": item.reservation.status,
            "status_label": item.reservation.get_status_display(),
        }
        for item in items
    ]


def reconcile_status(equipment) -> None:
    """Keep the item-level status consistent with open maintenance records.

    * If every unit is under open maintenance, the item is fully out of
      service (status = MAINTENANCE).
    * If only some units are under maintenance, the item stays AVAILABLE so
      the remaining units can still be reserved.
    """
    open_quantity = _open_maintenance_quantities().get(equipment.id, 0)
    if open_quantity >= equipment.total_quantity:
        if equipment.status != Equipment.Status.MAINTENANCE:
            equipment.status = Equipment.Status.MAINTENANCE
            equipment.save(update_fields=["status", "updated_at"])
    elif equipment.status == Equipment.Status.MAINTENANCE:
        equipment.status = Equipment.Status.AVAILABLE
        equipment.save(update_fields=["status", "updated_at"])
