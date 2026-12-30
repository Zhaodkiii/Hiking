import json
from datetime import datetime, timedelta
from uuid import uuid4

from django.conf import settings
from django.core.serializers.json import DjangoJSONEncoder
from django.db import transaction
from django.shortcuts import get_object_or_404
from django.utils import timezone

from common.exceptions import APIError
from hiking_records.models import HikingIdempotencyReceipt
from hiking_routes.models import RouteVersion
from hiking_routes.services import fingerprint, lock_catalog, visible_destinations

from .models import Participant, Plan, PlanMeeting, PlanRevision
from .presentation import (
    ACTIVE_TRIPS,
    MEMBER_STATUSES,
    accepted,
    application_data,
    can_briefing,
    can_read,
    current_participation,
    effective_join_state,
    effective_lifecycle,
    meeting_data,
    member_status,
    occupied,
    occupied_filter,
    plan_data,
    plan_query,
    route_available,
    itinerary_available,
    time_value,
    uuid_value,
)


PLAN_FIELDS = (
    "title", "intro", "visibility", "starts_at", "meet_at", "ends_eta", "signup_ends_at", "timezone",
    "min_people", "max_people", "public_meet_area", "requirements", "equipment", "transport_note",
    "cancellation_note", "cost_low_minor", "cost_high_minor", "currency",
)
CRITICAL_FIELDS = {
    "destination_id", "route_version_id", "starts_at", "meet_at", "ends_eta", "timezone", "requirements",
    "min_people", "cost_high_minor", "currency", "public_meet_area", "transport_note",
}
EMPTY_MEETING = {"lon": None, "lat": None, "address": "", "instructions": "", "emergency_guidance": ""}


class _PlanJSONEncoder(DjangoJSONEncoder):
    def default(self, value):
        if isinstance(value, datetime):
            return time_value(value)
        return super().default(value)


def wire(value):
    return json.loads(json.dumps(value, cls=_PlanJSONEncoder, allow_nan=False))


@transaction.atomic
def mutate(user, operation, key, request, work):
    """Reserve an idempotency key before any plan lock, including cross-plan replays."""
    digest = fingerprint(wire(request))
    receipt, created = HikingIdempotencyReceipt.objects.select_for_update().get_or_create(
        owner=user, operation=operation, key_digest=fingerprint(key),
        defaults={"request_hash": digest, "response": {}},
    )
    if not created:
        if receipt.request_hash != digest:
            raise APIError("IDEMPOTENCY_CONFLICT", status_code=409)
        data = receipt.response
        if data.get("route_available") and not RouteVersion.objects.filter(
            uuid=data["route_version_id"], route__uuid=data["route_id"], route__status="published",
            route__published_version__isnull=False, primary_destination__status="published",
            primary_destination__uuid=data["destination_id"], coverage="complete", demo=False,
        ).exists():
            data.update(route_available=False, route_id=None, route_version_id=None, difficulty=None)
            data.pop("route_preview_lines", None)
        return data
    from map_chat.journal import collect
    with collect():
        result = wire(work())
    receipt.response = result
    receipt.save(update_fields=["response"])
    return result


def lock_plan(plan_uuid):
    return get_object_or_404(Plan.objects.select_for_update(), uuid=plan_uuid)


def get_plan(plan_uuid, user):
    plan = get_object_or_404(plan_query(), uuid=plan_uuid)
    if not can_read(plan, user):
        raise APIError("PLAN_UNAVAILABLE", status_code=404)
    return plan


def require_owner(plan, user):
    if plan.organizer_id != user.pk:
        raise APIError("PLAN_UNAVAILABLE", status_code=404)


def _owner_check(plan, user, revision):
    require_owner(plan, user)
    if plan.hidden_at:
        raise APIError("ACTION_NOT_ALLOWED", status_code=403)
    if plan.revision != revision:
        raise APIError("REVISION_CONFLICT", status_code=409, details={"current_revision": plan.revision})


def _itinerary_check(plan, revision):
    if plan.itinerary_revision != revision:
        raise APIError("ITINERARY_CHANGED", status_code=409, details={"itinerary_revision": plan.itinerary_revision})


def _active(plan, now):
    if plan.hidden_at or effective_lifecycle(plan, now) not in ACTIVE_TRIPS:
        raise APIError("PLAN_UNAVAILABLE", status_code=409)


def _trip_editable(plan, now):
    _active(plan, now)
    if plan.starts_at and plan.starts_at <= now:
        raise APIError("PLAN_ALREADY_STARTED", status_code=409)


def _require_formal_account(user):
    from accounts.models import SocialIdentity

    providers = SocialIdentity.objects.filter(user=user).values_list("provider", flat=True)
    names = set(providers)
    if "device" in names and names.isdisjoint({"apple", "phone", "email", "google"}):
        raise APIError("FORMAL_ACCOUNT_REQUIRED", status_code=403)


def _record_revision(plan, user, *, reason="", public_diff=None, restricted_diff=None):
    PlanRevision.objects.create(
        plan=plan, revision=plan.revision, itinerary_revision=plan.itinerary_revision, changed_by=user,
        change_reason=reason, public_diff=wire(public_diff or {}), restricted_diff=wire(restricted_diff or {}),
    )


def bump(plan, user, *, reason="", public_diff=None, restricted_diff=None):
    plan.revision += 1
    plan.save()
    from push_core.reminders import reschedule
    reschedule(plan)
    _record_revision(plan, user, reason=reason, public_diff=public_diff, restricted_diff=restricted_diff)


def _notify(plan, kind, recipients, *, subject_uuid=None):
    from .extras import record_event

    record_event(plan, kind, {int(recipient) for recipient in recipients}, subject_uuid=subject_uuid)


def _member_recipients(plan):
    return plan.participants.filter(
        status__in=(Participant.Status.PENDING, *MEMBER_STATUSES),
    ).values_list("user_id", flat=True)


def _apply_fields(plan, values):
    old_destination_id = plan.destination_id
    if "destination_id" in values:
        destination = values["destination_id"]
        plan.destination = get_object_or_404(visible_destinations(), uuid=destination) if destination else None
    if "route_version_id" in values:
        version = values["route_version_id"]
        if version is None:
            plan.route_version = None
        else:
            plan.route_version = get_object_or_404(
                RouteVersion.objects.select_related("primary_destination", "route"), uuid=version,
            )
    elif old_destination_id != plan.destination_id and plan.route_version_id:
        plan.route_version = None

    if plan.route_version_id and plan.route_version.primary_destination_id != plan.destination_id:
        raise APIError("ROUTE_DESTINATION_MISMATCH", details={"route_version_id": "请选择此目的地下的线路版本"})
    if plan.route_version_id and not route_available(plan):
        raise APIError("ROUTE_VERSION_UNAVAILABLE", details={"route_version_id": "请选择可用的完整线路"})
    for field in PLAN_FIELDS:
        if field in values:
            setattr(plan, field, values[field])
    if plan.min_people > plan.max_people:
        raise APIError("INVALID_HEADCOUNT", details={"min_people": "最少人数不能超过最大人数"})
    costs = (plan.cost_low_minor, plan.cost_high_minor)
    if any(cost is not None for cost in costs):
        if None in costs or not plan.currency or costs[0] > costs[1]:
            raise APIError("INVALID_COST_RANGE", details={"cost_low_minor": "请填写完整费用和币种"})
    return plan


def _new_meeting(old, values):
    if "meeting" not in values:
        return old
    if values["meeting"] is None:
        return None
    result = {**(old or EMPTY_MEETING), **values["meeting"]}
    if (result["lon"] is None) != (result["lat"] is None):
        raise APIError("INCOMPLETE_MEETING_COORDINATES", details={"meeting": "经纬度需要同时填写"})
    return result


def _save_meeting(plan, details):
    old = meeting_data(plan)
    if old == details:
        return
    if details is None:
        PlanMeeting.objects.filter(plan=plan).delete()
        plan._state.fields_cache.pop("meeting_details", None)
    else:
        meeting, _ = PlanMeeting.objects.update_or_create(plan=plan, defaults=details)
        plan.meeting_details = meeting


def _apply_snapshots(plan):
    plan.destination_name_snapshot = plan.destination.name if plan.destination_id else ""
    plan.route_title_snapshot = plan.route_version.title if plan.route_version_id else ""


def _validate_publishable(plan, now, *, future_meeting):
    invalid = {}
    if len(plan.title) < 4:
        invalid["title"] = "标题至少需 4 个字符"
    if not plan.destination_id:
        invalid["destination_id"] = "请选择出发目的地"
    if not plan.starts_at or (future_meeting and plan.starts_at <= now):
        invalid["starts_at"] = "请选择未来的出发时间"
    if not plan.meet_at or (future_meeting and plan.meet_at <= now):
        invalid["meet_at"] = "请选择未来的集合时间"
    if not plan.ends_eta or (plan.starts_at and plan.ends_eta <= plan.starts_at):
        invalid["ends_eta"] = "预计结束时间须晚于出发时间"
    if plan.meet_at and plan.starts_at and plan.meet_at > plan.starts_at:
        invalid["meet_at"] = "集合时间须不晚于出发时间"
    if plan.visibility != Plan.Visibility.PRIVATE:
        if not itinerary_available(plan):
            invalid["route_version_id"] = "请选择可用的完整线路"
        if not plan.signup_ends_at or (plan.meet_at and plan.signup_ends_at > plan.meet_at):
            invalid["signup_ends_at"] = "报名截止须不晚于集合时间"
        if plan.signup_ends_at and future_meeting and plan.signup_ends_at <= now:
            invalid["signup_ends_at"] = "报名截止须晚于当前时间"
        if plan.max_people < 2:
            invalid["max_people"] = "招募计划至少可容纳 2 人"
    if invalid:
        raise APIError("PLAN_FIELDS_REQUIRED", details=invalid)


def _assert_current_route(plan):
    if plan.route_version_id and plan.route_version.route.published_version_id != plan.route_version_id:
        raise APIError("ROUTE_VERSION_UNAVAILABLE", status_code=409, details={"route_version_id": "请选择线路的当前版本"})


def create_draft(user, values):
    client_uuid = values["client_uuid"]
    plan, created = Plan.objects.get_or_create(organizer=user, client_uuid=client_uuid)
    if created:
        _apply_fields(plan, values)
        details = _new_meeting(None, values)
        plan.save()
        _save_meeting(plan, details)
        _record_revision(plan, user)
    return plan_data(plan, user, detail=True)


def publish(plan_uuid, user, values):
    lock_catalog()
    plan = lock_plan(plan_uuid)
    _owner_check(plan, user, values["revision"])
    if plan.lifecycle != Plan.Lifecycle.DRAFT:
        raise APIError("PLAN_ALREADY_PUBLISHED", status_code=409)
    plan.visibility = values.get("visibility", plan.visibility)
    if plan.visibility != Plan.Visibility.PRIVATE:
        _require_formal_account(user)
    now = timezone.now()
    _validate_publishable(plan, now, future_meeting=True)
    _assert_current_route(plan)
    plan.lifecycle = Plan.Lifecycle.SCHEDULED
    plan.join_state = Plan.JoinState.LOCKED if plan.visibility == Plan.Visibility.PRIVATE else Plan.JoinState.OPEN
    plan.published_at = now
    if plan.visibility == Plan.Visibility.INVITE and settings.IM_TRAIL_TEAMS:
        from map_chat.trail import new_code
        new_code(plan)
    _apply_snapshots(plan)
    bump(plan, user, public_diff={"lifecycle": {"from": Plan.Lifecycle.DRAFT, "to": plan.lifecycle}})
    if plan.max_people > 1:
        from .outings import retire_solo
        retire_solo(plan, user)
    return plan_data(plan, user, detail=True)


def _form(plan):
    return {
        **{field: getattr(plan, field) for field in PLAN_FIELDS},
        "destination_id": uuid_value(plan.destination), "route_version_id": uuid_value(plan.route_version),
    }


def edit(plan_uuid, user, values):
    lock_catalog()
    plan = lock_plan(plan_uuid)
    _owner_check(plan, user, values["revision"])
    now = timezone.now()
    draft = plan.lifecycle == Plan.Lifecycle.DRAFT
    if not draft:
        _trip_editable(plan, now)
    before = _form(plan)
    old_meeting = meeting_data(plan)
    _apply_fields(plan, values)
    after = _form(plan)
    details = _new_meeting(old_meeting, values)
    diff = {field: {"from": before[field], "to": after[field]} for field in before if before[field] != after[field]}
    meeting_changed = old_meeting != details
    if not diff and not meeting_changed:
        return plan_data(plan, user, detail=True, now=now)

    affected = []
    reconfirm_due_at = None
    key_change = bool(diff.keys() & CRITICAL_FIELDS or meeting_changed)
    if not draft:
        if "visibility" in diff and Plan.Visibility.PRIVATE in (before["visibility"], plan.visibility):
            raise APIError("PLAN_VISIBILITY_FIXED", status_code=409)
        if plan.max_people < occupied(plan, now):
            raise APIError("CAPACITY_BELOW_OCCUPANCY", status_code=409)
        _validate_publishable(plan, now, future_meeting=False)
        if "route_version_id" in diff:
            from map_chat.models import TeamRecommendation
            TeamRecommendation.objects.filter(plan=plan).delete()
            plan.route_revision += 1
            plan.adopted = []
            _assert_current_route(plan)
        if plan.meet_at <= now:
            raise APIError("INVALID_TIME_RANGE", status_code=409)
        _apply_snapshots(plan)
        if key_change:
            plan.itinerary_revision += 1
            affected_members = plan.participants.filter(occupied_filter(now))
            affected = list(affected_members.values_list("user_id", flat=True))
            if affected:
                min_minutes = getattr(settings, "HIKING_RECONFIRM_MIN_MINUTES", 15)
                window_hours = getattr(settings, "HIKING_RECONFIRM_WINDOW_HOURS", 24)
                reconfirm_due_at = min(plan.meet_at, now + timedelta(hours=window_hours))
                if reconfirm_due_at < now + timedelta(minutes=min_minutes):
                    raise APIError("RECONFIRM_WINDOW_TOO_SHORT", status_code=409)
                affected_members.update(
                    status=Participant.Status.RECONFIRM, reconfirm_due_at=reconfirm_due_at, updated_at=now,
                )
                plan.lifecycle = Plan.Lifecycle.SCHEDULED
                plan.confirmed_at = None
    if not draft and "visibility" in diff:
        from .extras import revoke_plan_invites
        # Old credentials must not grant access after a later switch back to invite-only.
        revoke_plan_invites(plan)
        plan.code = plan.code_expires_at = None
        if plan.visibility == Plan.Visibility.INVITE and settings.IM_TRAIL_TEAMS:
            from map_chat.trail import new_code
            new_code(plan)
    _save_meeting(plan, details)
    restricted_diff = {"meeting": {"from": old_meeting, "to": details}} if meeting_changed else {}
    if "transport_note" in diff:
        restricted_diff["transport_note"] = diff.pop("transport_note")
    bump(plan, user, reason=values["change_reason"], public_diff=diff, restricted_diff=restricted_diff)
    if not draft and key_change:
        _notify(plan, "itinerary_changed", _member_recipients(plan))
    result = plan_data(plan, user, detail=True, now=now)
    result.update(affected_count=len(affected), reconfirm_due_at=time_value(reconfirm_due_at))
    return result



def _ensure_membership_available(plan, now):
    _trip_editable(plan, now)
    if not itinerary_available(plan):
        raise APIError("ROUTE_VERSION_UNAVAILABLE", status_code=409)


def submit_application(plan_uuid, user, values):
    _require_formal_account(user)
    plan = lock_plan(plan_uuid)
    if not can_read(plan, user):
        raise APIError("PLAN_UNAVAILABLE", status_code=404)
    if plan.organizer_id == user.pk:
        raise APIError("ORGANIZER_ALREADY_INCLUDED", status_code=409)
    now = timezone.now()
    _ensure_membership_available(plan, now)
    _itinerary_check(plan, values["itinerary_revision"])
    if effective_join_state(plan, now) != Plan.JoinState.OPEN:
        raise APIError("SIGNUP_CLOSED", status_code=409)
    member = request_membership(plan, user, now, note=values["note"])
    _notify(plan, "application_pending", [plan.organizer_id], subject_uuid=member.uuid)
    return application_data(plan, member, now=now)


def request_membership(plan, user, now, *, source="plan", expires_at=None, note=""):
    """Called after validating the public listing, map marker or invitation under the plan lock."""
    from .outings import excluded

    if plan.organizer_id in excluded(user):
        raise APIError("ACTION_NOT_ALLOWED", status_code=403)
    member = current_participation(plan, user)
    if member and member_status(member, now) in (*MEMBER_STATUSES, Participant.Status.PENDING, Participant.Status.REMOVED):
        raise APIError("APPLICATION_ALREADY_EXISTS", status_code=409)
    if occupied(plan, now) >= plan.max_people:
        raise APIError("SOLD_OUT", status_code=409)
    previous = member.status if member else None
    if member is None:
        member = Participant(plan=plan, user=user)
    else:
        # A delayed approval must never decide a later application.
        member.uuid = uuid4()
    member.status = Participant.Status.PENDING
    member.application_source = source
    member.application_expires_at = expires_at
    member.application_note = note
    member.application_revision = plan.itinerary_revision
    member.confirmed_revision = None
    member.requested_at = now
    member.joined_at = member.departed_at = member.reconfirm_due_at = None
    member.decision_reason = ""
    member.save()
    _member_update(plan, user, member, previous)
    return member


def _member_update(plan, user, member, previous, *, reason=""):
    bump(plan, user, reason=reason, restricted_diff={"participant": {
        "id": str(member.uuid), "from": previous, "to": member.status,
        "itinerary_revision": plan.itinerary_revision,
    }})


def _self_application(plan, user):
    member = current_participation(plan, user)
    if member is None:
        raise APIError("APPLICATION_NOT_FOUND", status_code=404)
    return member


def reschedule_if_underfilled(plan):
    if plan.lifecycle == Plan.Lifecycle.CONFIRMED and accepted(plan) < plan.min_people:
        plan.lifecycle = Plan.Lifecycle.SCHEDULED
        plan.confirmed_at = None
        return True
    return False


def clear_live_membership(plan, user_id):
    if plan.transfer_to_id == user_id:
        plan.transfer_to = None
    if plan.adopted:
        from map_chat.models import Author
        author = Author.objects.filter(room__plan=plan, user_id=user_id).values_list("public_uuid", flat=True).first()
        plan.adopted = [value for value in plan.adopted if value != str(author)]
    record = plan.attendance.get(str(user_id))
    if record:
        retired = record.get("retired", [])
        if record.get("id"):
            retired.append(record["id"])
        plan.attendance[str(user_id)] = {"retired": retired}


def _end_membership(plan, user, member, now, status, *, reason="", kind):
    previous = member_status(member, now)
    was_member = previous in MEMBER_STATUSES
    member.status = status
    member.departed_at = now
    member.reconfirm_due_at = None
    member.decision_reason = reason
    member.save(update_fields=["status", "departed_at", "reconfirm_due_at", "decision_reason", "updated_at"])
    if was_member:
        clear_live_membership(plan, member.user_id)
    underfilled = was_member and (not plan.starts_at or now < plan.starts_at) and reschedule_if_underfilled(plan)
    _member_update(plan, user, member, previous, reason=reason)
    recipients = [member.user_id] if plan.organizer_id == user.pk else [plan.organizer_id]
    _notify(plan, kind, recipients, subject_uuid=member.uuid)
    if underfilled:
        _notify(plan, "underfilled", set(_member_recipients(plan)) | {plan.organizer_id})
    return application_data(plan, member, now=now)


def decide_membership(plan, member, approve, now):
    """Both plan and live views hold the same plan lock before deciding a request."""
    from .outings import excluded, retire_solo

    _active(plan, now)
    if member_status(member, now) != Participant.Status.PENDING:
        raise APIError("APPLICATION_NOT_PENDING", status_code=409)
    if member.application_source == "plan":
        _trip_editable(plan, now)
        if approve and not itinerary_available(plan):
            raise APIError("ROUTE_VERSION_UNAVAILABLE", status_code=409)
    if approve:
        if member.application_source == "map":
            from map_chat.discovery import visible
            from map_chat.models import Room
            if not visible(plan, Room.objects.get(plan=plan)):
                raise APIError("APPLICATION_NOT_PENDING", status_code=409)
        _itinerary_check(plan, member.application_revision)
        if not member.user.is_active or member.user_id in excluded(plan.organizer):
            raise APIError("ACTION_NOT_ALLOWED", status_code=403)
        if occupied(plan, now) >= plan.max_people:
            raise APIError("SOLD_OUT", status_code=409)
        retire_solo(plan, member.user)
        member.status = Participant.Status.ACCEPTED
        member.confirmed_revision = plan.itinerary_revision
        member.joined_at = now
    else:
        member.status = Participant.Status.REJECTED
        member.departed_at = now
    member.application_expires_at = None


def decide(plan_uuid, application_uuid, user, values):

    plan = lock_plan(plan_uuid)
    _owner_check(plan, user, values["revision"])
    now = timezone.now()
    member = get_object_or_404(plan.participants.select_related("user"), uuid=application_uuid)
    approve = values["decision"] == "approve"
    decide_membership(plan, member, approve, now)
    member.decision_reason = values["reason"]
    member.save()
    _member_update(plan, user, member, Participant.Status.PENDING, reason=values["reason"])
    _notify(plan, "application_approved" if approve else "application_rejected", [member.user_id], subject_uuid=member.uuid)
    return application_data(plan, member, now=now)


def refresh(plan_uuid, user, values):
    from .extras import blocked_between

    plan = lock_plan(plan_uuid)
    now = timezone.now()
    _ensure_membership_available(plan, now)
    _itinerary_check(plan, values["itinerary_revision"])
    member = _self_application(plan, user)
    if member_status(member, now) != Participant.Status.PENDING or not can_read(plan, user):
        raise APIError("APPLICATION_NOT_PENDING", status_code=409)
    if blocked_between(plan.organizer, user):
        raise APIError("ACTION_NOT_ALLOWED", status_code=403)
    if member.application_revision != plan.itinerary_revision:
        member.application_revision = plan.itinerary_revision
        member.save(update_fields=["application_revision", "updated_at"])
        _member_update(plan, user, member, Participant.Status.PENDING)
        _notify(plan, "application_refreshed", [plan.organizer_id], subject_uuid=member.uuid)
    return application_data(plan, member, now=now)


def withdraw(plan_uuid, user, *, keep_solo=False):
    plan = lock_plan(plan_uuid)
    now = timezone.now()
    _active(plan, now)
    member = _self_application(plan, user)
    if member_status(member, now) not in (*MEMBER_STATUSES, Participant.Status.PENDING):
        raise APIError("ACTION_NOT_ALLOWED", status_code=409)
    previous = member_status(member, now)
    result = _end_membership(plan, user, member, now, Participant.Status.WITHDRAWN, kind="withdrawn")
    if keep_solo and previous in MEMBER_STATUSES and plan.starts_at and plan.starts_at > now:
        from .models import Outing
        from .outings import ZONE, joined
        day = plan.starts_at.astimezone(ZONE).date()
        if not joined(plan.destination, day, user):
            Outing.objects.get_or_create(user=user, day=day, destination=plan.destination,
                                         defaults={"departure": plan.starts_at.astimezone(ZONE).time(),
                                                   "route_version": plan.route_version})
    return result


def reconfirm(plan_uuid, user, values):
    plan = lock_plan(plan_uuid)
    now = timezone.now()
    _active(plan, now)
    _itinerary_check(plan, values["itinerary_revision"])
    member = _self_application(plan, user)
    if member_status(member, now) != Participant.Status.RECONFIRM:
        raise APIError("RECONFIRM_NOT_AVAILABLE", status_code=409)
    if values["decision"] == "decline":
        return _end_membership(plan, user, member, now, Participant.Status.WITHDRAWN, kind="withdrawn")
    _ensure_membership_available(plan, now)
    member.status = Participant.Status.ACCEPTED
    member.application_revision = plan.itinerary_revision
    member.confirmed_revision = plan.itinerary_revision
    member.reconfirm_due_at = None
    member.save()
    _member_update(plan, user, member, Participant.Status.RECONFIRM)
    from .outings import retire_solo
    retire_solo(plan, user)
    _notify(plan, "reconfirmed", [plan.organizer_id], subject_uuid=member.uuid)
    return application_data(plan, member, now=now)


def remove(plan_uuid, participant_uuid, user, values):
    plan = lock_plan(plan_uuid)
    _owner_check(plan, user, values["revision"])
    now = timezone.now()
    _active(plan, now)
    member = get_object_or_404(plan.participants.select_related("user"), uuid=participant_uuid)
    if member_status(member, now) not in MEMBER_STATUSES:
        raise APIError("PARTICIPANT_NOT_ACTIVE", status_code=409)
    return _end_membership(
        plan, user, member, now, Participant.Status.REMOVED, kind="removed", reason=values["reason"],
    )


def confirm(plan_uuid, user, values):
    plan = lock_plan(plan_uuid)
    _owner_check(plan, user, values["revision"])
    now = timezone.now()
    _trip_editable(plan, now)
    if plan.lifecycle == Plan.Lifecycle.CONFIRMED:
        return plan_data(plan, user, detail=True, now=now)
    if plan.visibility != Plan.Visibility.PRIVATE:
        _ensure_membership_available(plan, now)
    if accepted(plan) < plan.min_people:
        raise APIError("NOT_ENOUGH_PARTICIPANTS", status_code=409)
    plan.lifecycle = Plan.Lifecycle.CONFIRMED
    plan.confirmed_at = now
    bump(plan, user, public_diff={"lifecycle": {"from": Plan.Lifecycle.SCHEDULED, "to": plan.lifecycle}})
    _notify(plan, "confirmed", plan.participants.filter(status=Participant.Status.ACCEPTED).values_list("user_id", flat=True))
    return plan_data(plan, user, detail=True, now=now)


def close_signup(plan_uuid, user, values):
    plan = lock_plan(plan_uuid)
    _owner_check(plan, user, values["revision"])
    now = timezone.now()
    _trip_editable(plan, now)
    if plan.visibility == Plan.Visibility.PRIVATE:
        raise APIError("ACTION_NOT_ALLOWED", status_code=409)
    if plan.join_state != Plan.JoinState.CLOSED:
        plan.join_state = Plan.JoinState.CLOSED
        bump(plan, user)
    return plan_data(plan, user, detail=True, now=now)


def cancel_plan(plan, user, reason):
    """Cancel an already locked plan, used by both organizers and moderation."""
    from .extras import revoke_plan_invites

    now = timezone.now()
    if plan.lifecycle != Plan.Lifecycle.CANCELLED:
        previous = plan.lifecycle
        recipients = set(_member_recipients(plan)) | {plan.organizer_id}
        recipients.discard(user.pk)
        from map_chat.models import TeamRecommendation
        TeamRecommendation.objects.filter(plan=plan).delete()
        plan.lifecycle = Plan.Lifecycle.CANCELLED
        plan.join_state = Plan.JoinState.LOCKED
        plan.cancel_reason = reason
        plan.cancelled_at = now
        plan.participants.filter(status__in=(Participant.Status.PENDING, Participant.Status.RECONFIRM)).update(
            status=Participant.Status.EXPIRED, departed_at=now, reconfirm_due_at=None, updated_at=now,
        )
        revoke_plan_invites(plan)
        bump(plan, user, reason=reason, public_diff={"lifecycle": {"from": previous, "to": Plan.Lifecycle.CANCELLED}})
        _notify(plan, "cancelled", recipients)
    return plan_data(plan, user, detail=True, now=now)


def cancel(plan_uuid, user, values):
    plan = lock_plan(plan_uuid)
    _owner_check(plan, user, values["revision"])
    if plan.lifecycle != Plan.Lifecycle.CANCELLED:
        _active(plan, timezone.now())
    return cancel_plan(plan, user, values["reason"])


def briefing(plan, user):
    from .extras import announcements_data

    if not can_briefing(plan, user):
        raise APIError("PLAN_BRIEFING_UNAVAILABLE", status_code=404)
    data = plan_data(plan, user, detail=True)
    revision = None
    if plan.itinerary_revision > 1:
        revision = plan.revisions.filter(itinerary_revision=plan.itinerary_revision).order_by("revision").first()
    fields = (
        "revision", "itinerary_revision", "meet_at", "starts_at", "timezone", "equipment", "requirements",
        "route_version_id", "route_id", "route_title", "destination_name",
        "updated_at", "server_time", "has_route", "route_available", "lifecycle", "destination_id", "difficulty",
    )
    return {
        "plan_id": str(plan.uuid), **{field: data[field] for field in fields},
        "meeting": meeting_data(plan), "announcements": announcements_data(plan),
        "route_preview_lines": data.get("route_preview_lines", []),
        "transport_note": plan.transport_note,
        "change_reason": revision.change_reason if revision else None,
        "public_diff": revision.public_diff if revision else {},
        "restricted_diff": revision.restricted_diff if revision else {},
    }
