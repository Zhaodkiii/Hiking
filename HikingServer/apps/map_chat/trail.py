"""Live map, invitation and recording operations for a published hiking plan."""

import secrets
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError
from datetime import timedelta

from django.conf import settings
from django.core.cache import caches
from django.db import IntegrityError, transaction
from django.db.models import Q
from django.utils.timezone import now

from common.exceptions import APIError
from hiking_plans.models import Participant, Plan
from hiking_plans.outings import ZONE, excluded
from hiking_plans.presentation import effective_lifecycle, member_status
from hiking_plans.services import (
    bump,
    clear_live_membership,
    decide_membership,
    request_membership,
    reschedule_if_underfilled,
)
from hiking_routes.models import RouteVersion
from hiking_routes.services import published_routes
from push_core.sources import trail as notify_trail

from . import discovery
from .core import avatar_page, fail, get_room, name, public_author
from .models import Author, Room, TeamMember

DAY = timedelta(days=1)


def available_routes():
    return RouteVersion.objects.filter(
        geometry__valid_route=True,
        pk__in=published_routes().order_by().values("published_version_id"),
        coverage__in=("complete", "partial"),
        distance_m__gt=0,
        demo=False,
    ).only("uuid", "title", "route_id", "primary_destination_id")


def publishable_route(version_id):
    if version_id and settings.IM_TRAIL_ROUTES:
        route = available_routes().filter(uuid=version_id).first()
        if route:
            return route
    fail("ROUTE_UNAVAILABLE", 409)


def accepted(plan):
    return plan.participants.filter(status="accepted", confirmed_revision=plan.itinerary_revision)


def new_code(plan):
    for _ in range(10):
        plan.code = f"{secrets.randbelow(1000000):06d}"
        plan.code_expires_at = min(now() + timedelta(minutes=15), plan.ends_eta)
        try:
            with transaction.atomic():
                plan.save(update_fields=["code", "code_expires_at"])
        except IntegrityError:
            continue
        return
    fail("CODE_UNAVAILABLE", 503)


def invalidate(plan):
    plan.code = plan.code_expires_at = None
    plan.participants.filter(application_source="code", status="pending").update(status="expired")


def join(plan, user):
    Participant.objects.update_or_create(
        plan=plan,
        user=user,
        defaults=dict(
            status="accepted",
            requested_at=now(),
            joined_at=now(),
            confirmed_revision=plan.itinerary_revision,
            departed_at=None,
        ),
    )


def trip_zone(plan):
    try:
        return ZoneInfo(plan.timezone) if plan.timezone else ZONE
    except (ValueError, ZoneInfoNotFoundError):
        return ZONE


def departure_day(plan):
    return plan.starts_at.astimezone(trip_zone(plan)).date() if plan.starts_at else None


def active_plans():
    stamp = now()
    return Plan.objects.filter(
        Q(lifecycle="confirmed") | Q(lifecycle="scheduled", meet_at__gt=stamp),
        ends_eta__gt=stamp, hidden_at=None, organizer__is_active=True, max_people__gte=2,
    )


def pending(plan):
    return plan.participants.filter(
        Q(application_expires_at=None) | Q(application_expires_at__gt=now()), status="pending"
    )


def members(room):
    ids = TeamMember.objects.filter(room=room, revoked_at=None).values("user_id")
    return Author.objects.filter(room=room, user_id__in=ids, user__is_active=True).select_related("user__hikingprofile")


def snapshot(plan, user, *, leaving=False):
    room = Room.objects.get(plan=plan)
    if not leaving:
        get_room(user, room.uuid)
    mine = Author.objects.get(room=room, user=user)
    leader = plan.organizer_id == user.pk
    stamp = now()
    day = departure_day(plan)
    ended = plan.ends_eta <= stamp or effective_lifecycle(plan, stamp) not in ("scheduled", "confirmed") or leaving
    data = dict(
        plan_id=str(plan.uuid),
        room_id=str(room.uuid),
        title=plan.title,
        my_id=str(mine.public_uuid),
        role="leader" if leader else "member",
        lifecycle="ended" if ended else "active",
        expires_at=plan.ends_eta,
        member_revision=room.member_revision,
        route_revision=plan.route_revision,
        itinerary_revision=plan.itinerary_revision,
        adopted_by_me=False,
        adopted_count=0,
        members=[],
        requests=[],
        destination_id=str(plan.destination.uuid) if plan.destination else None,
        destination_name=plan.destination.name if plan.destination else None,
        day=day.isoformat() if day else None,
        departure=plan.starts_at.astimezone(trip_zone(plan)).strftime("%H:%M") if plan.starts_at else None,
        meeting=getattr(getattr(plan, "meeting_details", None), "address", "") or plan.public_meet_area,
        recruiting=plan.visibility == "public" and plan.join_state == "open" and not ended
        and (not plan.signup_ends_at or plan.signup_ends_at > stamp),
        map_enabled=not ended and plan.map_consent is not None,
        map_visible=not ended and discovery.visible(plan, room),
        max_people=plan.max_people,
    )
    if ended:
        return data
    route = available_routes().filter(pk=plan.route_version_id).first() if plan.route_version_id else None
    if route:
        data.update(
            adopted_by_me=str(mine.public_uuid) in plan.adopted,
            route_version_id=str(route.uuid),
            route_title=route.title,
            route_id=str(route.route.uuid),
        )
    rows = list(members(room).exclude(user_id__in=excluded(user)).order_by("pk"))
    portraits = avatar_page((a.user for a in rows), viewer=user)
    for a in rows:
        person = public_author(a, portraits)
        person.pop("avatar_revision", None)
        person.pop("avatar_expires_at", None)
        person["role"] = "leader" if plan.organizer_id == a.user_id else "member"
        data["members"].append(person)
        if plan.transfer_to_id == a.user_id:
            data["transfer_to"] = person["id"]
        if route and person["id"] in plan.adopted:
            data["adopted_count"] += 1
    if leader:
        if plan.code and plan.code_expires_at and plan.code_expires_at > stamp:
            data.update(code=plan.code, code_expires_at=plan.code_expires_at)
        data["requests"] = [
            dict(id=str(r.uuid), name=name(r.user))
            for r in pending(plan).filter(application_revision=plan.itinerary_revision).select_related("user__hikingprofile")
            if r.application_source != "map" or data["map_visible"]
        ]
    return data


def listing(user):
    ids = TeamMember.objects.filter(user=user, revoked_at=None).values("room__plan_id")
    teams = active_plans().filter(pk__in=ids).order_by("-pk")
    return dict(items=[snapshot(t, user) for t in teams])


@transaction.atomic
def apply(user, body, replay=False):
    via_map = body.get("via_map", False)
    query = active_plans().select_for_update()
    if via_map and "plan_id" in body and "code" not in body:
        plan = query.filter(uuid=body["plan_id"]).first()
        if not plan:
            fail("TEAM_NOT_FOUND", 404)
    elif not via_map and "code" in body and "plan_id" not in body:
        plan = query.filter(code=body["code"], code_expires_at__gt=now()).first()
        if not plan:
            fail("CODE_EXPIRED", 404)
    else:
        fail("INVALID_ARGUMENT")
    room = Room.objects.get(plan=plan)
    # Approving a member changes the room revision, invalidating the public
    # sample. Let that member see the result before the next GPS update.
    if via_map and not discovery.visible(plan, room):
        if body["action"] != "status" or not members(room).filter(user=user).exists():
            fail("TEAM_NOT_FOUND", 404)
    if plan.organizer_id in excluded(user):
        fail("CONTACT_UNAVAILABLE", 403)
    rows = members(room)
    status = "available"
    result = dict(title=plan.title, leader_name=name(plan.organizer), count=rows.count())
    if plan.route_version_id:
        result["route_title"] = (
            available_routes().filter(pk=plan.route_version_id).values_list("title", flat=True).first()
        )
    if rows.filter(user=user).exists():
        status = "member"
        result["plan_id"] = str(plan.uuid)
    else:
        entry = plan.participants.filter(user=user).first()
        previous = member_status(entry, now())
        if previous in ("pending", "rejected"):
            status = previous
        if not replay and body["action"] == "apply" and status != "pending":
            try:
                entry = request_membership(
                    plan, user, now(), source="map" if via_map else "code",
                    expires_at=plan.ends_eta if via_map else plan.code_expires_at,
                )
            except APIError as error:
                if error.msg == "SOLD_OUT":
                    fail("TEAM_FULL", 409)
                fail("CONTACT_UNAVAILABLE", 403)
            notify_trail(plan, "applied", [plan.organizer_id], entry=entry)
            status = "pending"
        elif not replay and body["action"] == "withdraw" and status == "pending":
            entry.status = "withdrawn"
            entry.save()
            bump(plan, user)
            status = "available"
    return dict(result, status=status)


def finish(plan):
    notify_trail(plan,"ended",[plan.organizer_id,*accepted(plan).values_list("user_id",flat=True)])
    discovery.clear(plan)
    invalidate(plan)
    plan.participants.filter(status="pending").update(status="expired")
    plan.transfer_to = None
    plan.lifecycle = "completed"
    plan.join_state = "locked"
    bump(plan, plan.organizer)


def expire_teams():
    due = Plan.objects.filter(ends_eta__lte=now(), lifecycle="confirmed", max_people__gte=2)
    for pk in due.values_list("pk", flat=True)[:100]:
        with transaction.atomic():
            plan = due.select_for_update().filter(pk=pk).first()
            if plan:
                finish(plan)


def finish_if_complete(plan, room):
    # A member can visit a future plan during an unrelated recording.
    if plan.starts_at and plan.starts_at > now():
        return False
    # A missing report is unknown. A lost GPS fix or a disconnected client never counts.
    if all(
        plan.attendance.get(str(uid), {}).get("finished", False)
        for uid in members(room).values_list("user_id", flat=True)
    ):
        finish(plan)
        return True
    return False


def attendance(plan, room, user, body):
    key = str(user.pk)
    current = plan.attendance.get(key, {})
    activity = (body.get("activity_id") or "").lower()
    previous = current.get("id")
    retired = current.get("retired", [])
    if activity and activity in retired:
        fail("ACTIVITY_CHANGED", 409)
    done = body["action"] == "finish_activity"
    if previous and previous != activity:
        if done or not activity:
            fail("ACTIVITY_CHANGED", 409)
        retired.append(previous)
    if activity and previous == activity and current.get("finished") and not done:
        fail("ACTIVITY_CHANGED", 409)
    plan.attendance[key] = dict(id=activity, finished=done, retired=retired)
    if done:
        if plan.starts_at and plan.starts_at > now():
            plan.attendance[key]["finished"] = False
        from .sharing import revoke_team_lease

        if plan.organizer_id == user.pk:
            discovery.clear(plan)
            plan.save(update_fields=["map_consent"])
        revoke_team_lease(room, user.pk)
        if finish_if_complete(plan, room):
            return
    plan.save(update_fields=["attendance"])


def mutate(plan, user, body):
    action = body["action"]
    room = Room.objects.select_for_update().get(plan=plan)
    get_room(
        user,
        room.uuid,
        write=not (action == "map_visibility" and not body.get("map_visible"))
        and action
        not in (
            "finish_activity",
            "leave",
            "end",
            "decline_transfer",
            "revoke_code",
            "cancel_transfer",
        ),
    )
    if body.get("expected_member_revision", room.member_revision) != room.member_revision:
        fail("REVISION_CONFLICT", 409, current_revision=room.member_revision)
    if body.get("expected_itinerary_revision", plan.itinerary_revision) != plan.itinerary_revision:
        fail("ITINERARY_CHANGED", 409, current_revision=plan.itinerary_revision)
    if not plan.ends_eta or effective_lifecycle(plan, now()) not in ("scheduled", "confirmed"):
        if action == "finish_activity":
            return
        fail("TEAM_ENDED", 409)
    if action in ("finish_activity", "resume_activity"):
        attendance(plan, room, user, body)
        return
    leader = user.pk == plan.organizer_id
    if action not in ("adopt", "leave", "accept_transfer", "decline_transfer") and not leader:
        fail("LEADER_REQUIRED", 403)
    rows = members(room)
    changes = {}
    if action == "map_visibility":
        discovery.change(plan, room, body["map_visible"])
        plan.save(update_fields=["map_consent"])
        return
    elif action in ("publish", "adopt", "clear"):
        if not settings.IM_TRAIL_ROUTES and action != "clear":
            fail("ROUTE_UNAVAILABLE", 409)
        if body.get("route_revision") != plan.route_revision:
            fail("ROUTE_CHANGED", 409)
        if action == "adopt":
            if not available_routes().filter(pk=plan.route_version_id).exists():
                fail("ROUTE_UNAVAILABLE", 409)
            key = str(rows.get(user=user).public_uuid)
            if key not in plan.adopted:
                plan.adopted.append(key)
        else:
            route = None
            if action == "publish":
                route = publishable_route(body.get("route_version_id"))
            if route and plan.destination_id and route.primary_destination_id != plan.destination_id:
                fail("ROUTE_UNAVAILABLE", 409)
            if route != plan.route_version:
                plan.route_revision += 1
                plan.adopted = []
                changes["route_version_id"] = {
                    "from": str(plan.route_version.uuid) if plan.route_version_id else None,
                    "to": str(route.uuid) if route else None,
                }
                plan.route_version = route
                plan.route_title_snapshot = route.title if route else ""
                notify_trail(plan,"route_changed",rows.exclude(user=user).values_list("user_id",flat=True))
    elif action in ("refresh_code", "revoke_code"):
        invalidate(plan)
        if action == "refresh_code":
            new_code(plan)
    elif action in ("approve", "reject"):
        entry = pending(plan).filter(uuid=body.get("target_id")).first()
        if not entry:
            fail("REQUEST_EXPIRED", 409)
        try:
            decide_membership(plan, entry, action == "approve", now())
        except APIError as error:
            codes = {"APPLICATION_NOT_PENDING": "REQUEST_EXPIRED", "SOLD_OUT": "TEAM_FULL",
                     "ACTION_NOT_ALLOWED": "CONTACT_UNAVAILABLE"}
            fail(codes.get(error.msg, error.msg), error.status_code)
        entry.save()
        notify_trail(plan, "approved" if action == "approve" else "rejected", [entry.user_id], entry=entry)
    elif action in ("transfer", "remove", "leave"):
        target = (
            rows.filter(user=user).first()
            if action == "leave"
            else rows.filter(public_uuid=body.get("target_id")).first()
        )
        if not target:
            fail("TEAM_MEMBER_NOT_FOUND", 404)
        if target.user_id == plan.organizer_id:
            if action == "leave" and rows.count() == 1:
                finish(plan)
                return
            fail("TRANSFER_REQUIRED", 409)
        if action == "transfer":
            plan.transfer_to = target.user
            notify_trail(plan,"transfer_requested",[target.user_id])
        else:
            participant = accepted(plan).get(user=target.user)
            participant.status = "withdrawn" if action == "leave" else "removed"
            participant.departed_at = now()
            participant.save()
            if action=="remove":
                notify_trail(plan,"removed",[target.user_id])
            clear_live_membership(plan, target.user_id)
            if plan.starts_at and plan.starts_at > now():
                reschedule_if_underfilled(plan)
            if finish_if_complete(plan, room):
                return
    elif action in ("accept_transfer", "decline_transfer"):
        if plan.transfer_to_id != user.pk or not accepted(plan).filter(user=user).exists():
            fail("TRANSFER_EXPIRED", 409)
        notify_trail(plan,"transfer_resolved",[plan.organizer_id])
        if action == "accept_transfer":
            previous = plan.organizer
            join(plan, previous)
            plan.organizer = user
            plan.save(update_fields=["organizer"])
            accepted(plan).filter(user=user).delete()
            discovery.clear(plan)
            invalidate(plan)
        plan.transfer_to = None
    elif action == "cancel_transfer":
        notify_trail(plan,"transfer_resolved",[plan.transfer_to_id])
        plan.transfer_to = None
    elif action == "extend":
        plan.ends_eta += DAY
    elif action == "end":
        finish(plan)
        return
    else:
        fail("INVALID_ARGUMENT")
    bump(plan, user, public_diff=changes)


@transaction.atomic
def handle(op, request, body, **kwargs):
    user = request.user
    replay = getattr(request, "im_replay", False)
    if not settings.IM_TRAIL_TEAMS and not (
        op == "trailChange"
        and (
            body.get("action") in ("end", "leave", "revoke_code", "finish_activity")
            or (body.get("action") == "map_visibility" and not body.get("map_visible"))
        )
    ):
        fail("TEAM_DISABLED", 403)
    if op == "trailNearby":
        return discovery.nearby(user, body)
    if op == "trailList":
        return listing(user)
    if op == "trailJoin":
        lookup = {"plan__uuid": body["plan_id"]} if "plan_id" in body else {"plan__code": body["code"]}
        if body["action"] != "status" or not Participant.objects.filter(user=user, **lookup).exists():
            cache = caches["map_chat"]
            key = f"trail:join:{user.pk}:{int(now().timestamp()) // 60}"
            cache.add(key, 0, timeout=90)
            if cache.incr(key) > 15:
                fail("RATE_LIMITED", 429)
        return apply(user, body, replay)
    plans = Plan.objects.select_for_update() if op == "trailChange" else Plan.objects
    plan = plans.filter(uuid=kwargs["plan_id"], max_people__gte=2, ends_eta__isnull=False).first()
    if not plan or not Room.objects.filter(plan=plan).exists():
        fail("TEAM_NOT_FOUND", 404)
    if op == "trailChange" and not replay:
        mutate(plan, user, body)
    return snapshot(plan, user, leaving=body.get("action") == "leave")
