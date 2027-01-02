from datetime import timezone as utc_timezone

from django.db.models import Count, F, Q
from django.utils import timezone

from hiking_routes.geo_store import preview_geometry
from hiking_routes.models import Destination, Route

from .extras import blocked_between, invite_access
from .models import Participant, Plan, PlanMeeting


ACTIVE_TRIPS = (Plan.Lifecycle.SCHEDULED, Plan.Lifecycle.CONFIRMED)
MEMBER_STATUSES = (Participant.Status.ACCEPTED, Participant.Status.RECONFIRM)
INACTIVE_TRIPS = (Plan.Lifecycle.CANCELLED, Plan.Lifecycle.COMPLETED, Plan.Lifecycle.EXPIRED)


def time_value(value):
    return value.astimezone(utc_timezone.utc).isoformat().replace("+00:00", "Z") if value else None


def uuid_value(value):
    return str(value.uuid) if value else None


def profile(user):
    # Username is an authentication identifier and can be derived from a phone or email.
    hiker = getattr(user, "hikingprofile", None)
    return {"id": user.pk, "display_name": hiker.nickname if hiker else f"徒步者 {user.pk}"}


def plan_query():
    return Plan.objects.select_related(
        "organizer__hikingprofile", "destination", "route_version__route",
    ).defer(
        "destination__draft", "destination__guide", "route_version__public_waypoints",
        "route_version__public_photos", "route_version__elevation_profile", "route_version__description",
    )


def current_participation(plan, user):
    if not user.is_authenticated or user.pk == plan.organizer_id:
        return None
    return plan.participants.filter(user=user).first()


def occupied_filter(now, relation=""):
    return (
        Q(**{f"{relation}status": Participant.Status.ACCEPTED}) |
        Q(**{f"{relation}status": Participant.Status.RECONFIRM, f"{relation}reconfirm_due_at__gt": now})
    )


def occupied(plan, now):
    annotated = getattr(plan, "occupied_member_count", None)
    if annotated is None:
        annotated = plan.participants.filter(occupied_filter(now)).count()
    return 1 + annotated


def accepted(plan):
    return 1 + plan.participants.filter(status=Participant.Status.ACCEPTED).count()


def member_status(participant, now):
    if participant is None:
        return None
    if participant.status == Participant.Status.PENDING and participant.application_expires_at and participant.application_expires_at <= now:
        return Participant.Status.EXPIRED
    if participant.status == Participant.Status.RECONFIRM and (
        participant.reconfirm_due_at is None or participant.reconfirm_due_at <= now
    ):
        return Participant.Status.EXPIRED
    return participant.status


def route_available(plan):
    if not plan.route_version_id or not plan.destination_id:
        return False
    version = plan.route_version
    route = version.route
    return (
        route.status == Route.Status.PUBLISHED and route.published_version_id is not None
        and plan.destination.status == Destination.Status.PUBLISHED
        and version.primary_destination_id == plan.destination_id
        and version.coverage == "complete" and not version.demo
    )


def itinerary_available(plan):
    if plan.route_version_id:
        return route_available(plan)
    return bool(plan.destination_id and plan.destination.status == Destination.Status.PUBLISHED)


def available_route_filter():
    return Q(route_version=None, destination__status=Destination.Status.PUBLISHED) | Q(
        destination__status=Destination.Status.PUBLISHED,
        route_version__coverage="complete", route_version__demo=False,
        route_version__route__status=Route.Status.PUBLISHED,
        route_version__route__published_version__isnull=False,
        route_version__primary_destination_id=F("destination_id"),
    )


def effective_lifecycle(plan, now):
    if plan.lifecycle == Plan.Lifecycle.SCHEDULED and plan.meet_at and plan.meet_at <= now:
        return Plan.Lifecycle.EXPIRED
    if plan.lifecycle == Plan.Lifecycle.CONFIRMED and plan.ends_eta and plan.ends_eta <= now:
        return Plan.Lifecycle.COMPLETED
    return plan.lifecycle


def effective_join_state(plan, now):
    if (
        effective_lifecycle(plan, now) not in ACTIVE_TRIPS
        or plan.visibility == Plan.Visibility.PRIVATE
        or not itinerary_available(plan)
        or (plan.starts_at and plan.starts_at <= now)
    ):
        return Plan.JoinState.LOCKED
    if plan.signup_ends_at and plan.signup_ends_at <= now:
        return Plan.JoinState.CLOSED
    return plan.join_state


def can_read(plan, user):
    if user.is_authenticated and user.pk == plan.organizer_id:
        return True
    if plan.hidden_at or plan.lifecycle == Plan.Lifecycle.DRAFT or plan.visibility == Plan.Visibility.PRIVATE:
        return False
    person = current_participation(plan, user)
    if plan.visibility == Plan.Visibility.PUBLIC:
        return plan.lifecycle != Plan.Lifecycle.CANCELLED or person is not None
    if person and (
        member_status(person, timezone.now()) in MEMBER_STATUSES or plan.lifecycle == Plan.Lifecycle.CANCELLED
    ):
        return True
    return invite_access(plan, user)


def can_briefing(plan, user):
    if not user.is_authenticated:
        return False
    if user.pk == plan.organizer_id:
        return not plan.hidden_at
    now = timezone.now()
    if plan.hidden_at or effective_lifecycle(plan, now) not in (*ACTIVE_TRIPS, Plan.Lifecycle.COMPLETED):
        return False
    return member_status(current_participation(plan, user), now) in MEMBER_STATUSES


def meeting_data(plan):
    try:
        meeting = plan.meeting_details
    except PlanMeeting.DoesNotExist:
        return None
    return {field: getattr(meeting, field) for field in (
        "lat", "lon", "address", "instructions", "emergency_guidance",
    )}


def _actions(plan, user, now, person, lifecycle, join_state, seats_remaining):
    started = plan.starts_at is not None and plan.starts_at <= now
    if not user.is_authenticated:
        return ["apply"] if join_state == Plan.JoinState.OPEN and seats_remaining > 0 else []
    if user.pk == plan.organizer_id:
        if plan.hidden_at:
            return []
        if lifecycle == Plan.Lifecycle.DRAFT:
            return ["edit", "publish"]
        if lifecycle not in ACTIVE_TRIPS:
            return ["briefing"] if lifecycle == Plan.Lifecycle.COMPLETED else []
        if started:
            return ["briefing", "manage", "cancel"]
        actions = ["briefing", "manage", "edit", "cancel"]
        if (
            join_state == Plan.JoinState.OPEN
            and plan.visibility != Plan.Visibility.PRIVATE
        ):
            actions.append("close_signup")
        if lifecycle == Plan.Lifecycle.SCHEDULED and accepted(plan) >= plan.min_people and (
            plan.visibility == Plan.Visibility.PRIVATE or itinerary_available(plan)
        ):
            actions.append("confirm")
        return actions

    status = member_status(person, now)
    if lifecycle not in ACTIVE_TRIPS:
        return ["briefing"] if can_briefing(plan, user) else []
    if status == Participant.Status.RECONFIRM:
        actions = ["withdraw", "briefing"]
        if not started and itinerary_available(plan):
            actions.append("reconfirm")
        return actions
    if status == Participant.Status.ACCEPTED:
        return ["withdraw", "briefing"]
    if status == Participant.Status.PENDING:
        actions = ["withdraw"]
        if (
            not started and person.application_revision != plan.itinerary_revision and itinerary_available(plan)
            and not blocked_between(plan.organizer, user) and can_read(plan, user)
        ):
            actions.append("refresh")
        return actions
    if status == Participant.Status.REMOVED or join_state != Plan.JoinState.OPEN or seats_remaining < 1:
        return []
    return [] if blocked_between(plan.organizer, user) else ["apply"]


def _sample(values, limit):
    if len(values) <= limit:
        return values
    return [values[i * (len(values) - 1) // (limit - 1)] for i in range(limit)]


def _route_preview_lines(geometry):
    """Bound list payloads and keep separate published track segments separate."""
    if not geometry:
        return []
    coordinates = geometry.get("coordinates", [])
    if geometry.get("type") == "LineString":
        segments = [coordinates]
    elif geometry.get("type") == "MultiLineString":
        segments = coordinates
    else:
        return []
    return [
        [point[:2] for point in _sample(segment, 24)]
        for segment in _sample(segments, 4) if len(segment) >= 2
    ]


def plan_data(plan, user, *, detail=False, now=None, route_preview=True):
    now = now or timezone.now()
    person = current_participation(plan, user)
    owner = user.is_authenticated and user.pk == plan.organizer_id
    lifecycle = effective_lifecycle(plan, now)
    join_state = effective_join_state(plan, now)
    available = route_available(plan)
    seats_remaining = max(0, plan.max_people - occupied(plan, now))
    status = member_status(person, now)
    role = "organizer" if owner else "member" if status in MEMBER_STATUSES else "applicant" if person else None
    data = {
        "id": str(plan.uuid), "client_uuid": str(plan.client_uuid) if owner else None,
        "title": plan.title, "intro": plan.intro,
        "organizer": profile(plan.organizer),
        "destination_id": uuid_value(plan.destination),
        "has_route": bool(plan.route_version_id),
        "route_version_id": uuid_value(plan.route_version) if available else None,
        "route_id": uuid_value(plan.route_version.route) if available else None,
        "destination_name": plan.destination_name_snapshot or (plan.destination.name if plan.destination else None),
        "route_title": plan.route_title_snapshot or (plan.route_version.title if plan.route_version else None),
        "difficulty": plan.route_version.difficulty if available else None,
        "visibility": plan.visibility, "lifecycle": lifecycle, "join_state": join_state,
        "revision": plan.revision, "itinerary_revision": plan.itinerary_revision,
        "timezone": plan.timezone, "min_people": plan.min_people, "max_people": plan.max_people,
        "seats_remaining": seats_remaining, "public_meet_area": plan.public_meet_area,
        "requirements": plan.requirements, "equipment": plan.equipment,
        "transport_note": plan.transport_note if detail and owner else "", "cancellation_note": plan.cancellation_note,
        "cost_low_minor": plan.cost_low_minor, "cost_high_minor": plan.cost_high_minor, "currency": plan.currency,
        "role": role, "application_status": status, "route_available": available,
        "allowed_actions": _actions(plan, user, now, person, lifecycle, join_state, seats_remaining),
        "needs_attention": status == Participant.Status.RECONFIRM,
        "action_due_at": time_value(person.reconfirm_due_at) if status == Participant.Status.RECONFIRM else None,
        "server_time": time_value(now),
    }
    for field in (
        "starts_at", "meet_at", "ends_eta", "signup_ends_at", "created_at", "updated_at",
        "confirmed_at", "cancelled_at",
    ):
        data[field] = time_value(getattr(plan, field))
    if available and route_preview:
        data["route_preview_lines"] = _route_preview_lines(preview_geometry(plan.route_version))
    if detail and owner and not plan.hidden_at:
        data["meeting"] = meeting_data(plan)
    if plan.lifecycle == Plan.Lifecycle.CANCELLED and (owner or person):
        data["cancel_reason"] = plan.cancel_reason
    return data


def application_data(plan, participant, *, now=None):
    now = now or timezone.now()
    status = member_status(participant, now)
    actions = []
    if effective_lifecycle(plan, now) in ACTIVE_TRIPS:
        if status in (Participant.Status.PENDING, Participant.Status.ACCEPTED, Participant.Status.RECONFIRM):
            actions.append("withdraw")
        if status == Participant.Status.RECONFIRM:
            actions.append("reconfirm")
        if status == Participant.Status.PENDING and participant.application_revision != plan.itinerary_revision:
            actions.append("refresh")
    return {
        "application_id": str(participant.uuid), "plan_id": str(plan.uuid), "user": profile(participant.user),
        "status": status, "note": participant.application_note, "decision_reason": participant.decision_reason,
        "itinerary_revision": participant.application_revision,
        "confirmed_revision": participant.confirmed_revision, "seats_remaining": max(0, plan.max_people - occupied(plan, now)),
        "reconfirm_due_at": time_value(participant.reconfirm_due_at),
        "requested_at": time_value(participant.requested_at), "joined_at": time_value(participant.joined_at),
        "allowed_actions": actions, "revision": plan.revision,
    }


def public_plans(now):
    return recruitment_plans(now)


def recruitment_scope(now, *, include_invites_for=None):
    scope = Q(visibility=Plan.Visibility.PUBLIC)
    if include_invites_for is not None:
        scope |= Q(visibility=Plan.Visibility.INVITE, organizer_id=include_invites_for)
    return plan_query().filter(
        available_route_filter(), scope,
        hidden_at__isnull=True, lifecycle__in=ACTIVE_TRIPS,
        starts_at__gt=now,
    ).filter(Q(lifecycle=Plan.Lifecycle.CONFIRMED) | Q(meet_at__gt=now))


def recruitment_plans(now, *, include_invites_for=None):
    return recruitment_scope(now, include_invites_for=include_invites_for).annotate(
        occupied_member_count=Count("participants", filter=occupied_filter(now, "participants__"))
    ).order_by("starts_at", "id")
