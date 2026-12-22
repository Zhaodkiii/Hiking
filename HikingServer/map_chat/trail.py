"""HK-27. One team, one plan, one membership and one room across all entry points."""

import secrets
from datetime import UTC, date, time, timedelta
from uuid import uuid4

from push_core.sources import trail as notify_trail

from django.conf import settings
from django.core.cache import caches
from django.db import IntegrityError, transaction
from django.utils.timezone import now

from common.exceptions import APIError
from hiking_plans.models import Participant, Plan
from hiking_plans.outings import excluded, instant, today
from hiking_routes.geometry import normalize_segments
from hiking_routes.models import RouteVersion
from hiking_routes.services import published_routes, visible_destinations

from . import discovery
from .core import avatar_page, fail, get_room, name, public_author
from .models import Author, Room, TeamMember, TrailRequest, TrailTeam

DAY = timedelta(days=1)


def available_routes():
    return RouteVersion.objects.filter(
        pk__in=published_routes().order_by().values("published_version_id"),
        coverage__in=("complete", "partial"),
        geometry__profile__samples__0__isnull=False,
        distance_m__gt=0,
        demo=False,
    )


def publishable_route(version_id):
    route = available_routes().filter(uuid=version_id).first()
    if route and settings.IM_TRAIL_ROUTES:
        try:
            geometry = route.geometry
            if geometry.get("type") == "MultiLineString":
                segments = normalize_segments(geometry.get("coordinates"))
                if any(len(set(segment)) > 1 for segment in segments):
                    return route
        except APIError:
            pass
    fail("ROUTE_UNAVAILABLE", 409)


def accepted(plan):
    return plan.participants.filter(status="accepted", confirmed_revision=plan.itinerary_revision)


def new_code(team):
    for _ in range(10):
        team.code = f"{secrets.randbelow(1000000):06d}"
        team.code_expires_at = min(now() + timedelta(minutes=15), team.expires_at)
        try:
            with transaction.atomic():
                team.save(update_fields=["code", "code_expires_at"])
        except IntegrityError:
            continue
        return
    fail("CODE_UNAVAILABLE", 503)


def invalidate(team):
    team.code = team.code_expires_at = None
    team.applications.filter(public=False, via_map=False, state="pending").update(state="expired")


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


def configure(team, body):
    """Omitted edit fields are unchanged. Explicit null clears optional details."""
    plan = team.plan
    stamp = now()
    previous_listing = plan.destination_id, team.day
    if "title" in body:
        plan.title = body["title"].strip()
    if not plan.title:
        if plan.pk:
            fail("INVALID_ARGUMENT")
        plan.title = f"{name(plan.organizer)[:24]}的小队"
    if "destination_id" in body:
        destination_id = body["destination_id"]
        plan.destination = (
            visible_destinations().filter(uuid=destination_id).first() if destination_id else None
        )
        if destination_id and not plan.destination:
            fail("INVALID_ARGUMENT")
        plan.destination_name_snapshot = plan.destination.name if plan.destination else ""
    if "day" in body:
        team.day = date.fromisoformat(body["day"]) if body["day"] else None
        if team.day and not today() <= team.day <= today() + timedelta(days=366):
            fail("INVALID_ARGUMENT")
    if "departure" in body:
        team.departure = time.fromisoformat(body["departure"]) if body["departure"] else None
    if "meeting" in body:
        plan.public_meet_area = (body["meeting"] or "").strip()
    plan.max_people = body.get("max_people", plan.max_people)
    if plan.pk and plan.max_people < 1 + accepted(plan).count():
        fail("TEAM_FULL", 409)
    recruiting = body.get("recruiting", plan.visibility == "public")
    if recruiting and not (team.day and plan.destination and plan.destination.status == "published"):
        fail("INVALID_ARGUMENT")
    # Do not admit someone who applied to a different outing date or destination.
    if plan.visibility == "public" and (
        not recruiting or previous_listing != (plan.destination_id, team.day)
    ):
        team.applications.filter(public=True, state="pending").update(state="expired")
    plan.visibility = "public" if recruiting else "private"
    plan.join_state = "open" if recruiting else "locked"
    plan.published_at = (plan.published_at or stamp) if recruiting else None
    plan.starts_at = instant(team.day, team.departure or time.min) if team.day else None
    plan.meet_at = plan.starts_at if team.departure else None
    if team.day:
        team.expires_at = max(team.expires_at, instant(team.day + DAY).astimezone(UTC))
    plan.ends_eta = team.expires_at
    if plan.pk:
        plan.revision += 1
    plan.save()


@transaction.atomic
def create(user, body):
    stamp = now()
    route = None
    if body.get("route_version_id"):
        route = publishable_route(body["route_version_id"])
    plan = Plan(
        client_uuid=uuid4(),
        organizer=user,
        max_people=20,
        route_version=route,
        lifecycle="confirmed",
        confirmed_at=stamp,
    )
    team = TrailTeam(plan=plan, expires_at=stamp + DAY, route_revision=int(bool(route)))
    configure(team, body)
    team.save()
    new_code(team)
    return team


def members(room):
    ids = TeamMember.objects.filter(room=room, revoked_at=None).values("user_id")
    return Author.objects.filter(room=room, user_id__in=ids, user__is_active=True).select_related("user")


def snapshot(team, user, *, leaving=False):
    plan = team.plan
    room = Room.objects.get(plan=plan)
    if not leaving:
        get_room(user, room.uuid)
    mine = Author.objects.get(room=room, user=user)
    leader = plan.organizer_id == user.pk
    ended = team.expires_at <= now() or plan.lifecycle != "confirmed" or leaving
    data = dict(
        plan_id=str(plan.uuid),
        room_id=str(room.uuid),
        title=plan.title,
        my_id=str(mine.public_uuid),
        role="leader" if leader else "member",
        lifecycle="ended" if ended else "active",
        expires_at=team.expires_at,
        member_revision=room.member_revision,
        route_revision=team.route_revision,
        itinerary_revision=plan.itinerary_revision,
        adopted_by_me=False,
        adopted_count=0,
        members=[],
        requests=[],
        destination_id=str(plan.destination.uuid) if plan.destination else None,
        destination_name=plan.destination.name if plan.destination else None,
        day=team.day.isoformat() if team.day else None,
        departure=team.departure.strftime("%H:%M") if team.departure else None,
        meeting=plan.public_meet_area,
        recruiting=plan.visibility == "public",
        map_enabled=not ended and team.map_consent is not None,
        map_visible=not ended and discovery.visible(team, room),
        max_people=plan.max_people,
    )
    if ended:
        return data
    route = available_routes().filter(pk=plan.route_version_id).first() if plan.route_version_id else None
    if route:
        data.update(
            adopted_by_me=str(mine.public_uuid) in team.adopted,
            route_version_id=str(route.uuid),
            route_title=route.title,
            route_id=str(route.route.uuid),
        )
    rows = list(members(room).exclude(user_id__in=excluded(user)).order_by("pk"))
    portraits = avatar_page(a.user for a in rows)
    for a in rows:
        person = public_author(a, portraits)
        person.pop("avatar_revision", None)
        person.pop("avatar_expires_at", None)
        person["role"] = "leader" if plan.organizer_id == a.user_id else "member"
        data["members"].append(person)
        if team.transfer_to_id == a.user_id:
            data["transfer_to"] = person["id"]
        if route and person["id"] in team.adopted:
            data["adopted_count"] += 1
    if leader:
        if team.code and team.code_expires_at > now():
            data.update(code=team.code, code_expires_at=team.code_expires_at)
        data["requests"] = [
            dict(id=str(r.uuid), name=name(r.user))
            for r in team.applications.filter(state="pending", expires_at__gt=now()).select_related("user")
            if not r.via_map or data["map_visible"]
        ]
    return data


def listing(user):
    ids = TeamMember.objects.filter(user=user, revoked_at=None).values("room__plan_id")
    teams = TrailTeam.objects.filter(
        plan_id__in=ids,
        expires_at__gt=now(),
        plan__lifecycle="confirmed",
        plan__hidden_at=None,
        plan__organizer__is_active=True,
    ).order_by("-pk")
    return dict(items=[snapshot(t, user) for t in teams])


def publicly_joinable(team):
    plan = team.plan
    return (
        plan.visibility == "public"
        and plan.join_state == "open"
        and plan.destination
        and plan.destination.status == "published"
        and team.day
        and team.day >= today()
    )


@transaction.atomic
def apply(user, body, replay=False):
    via_map = body.get("via_map", False)
    public = "plan_id" in body and not via_map
    if ("plan_id" in body) == ("code" in body) or (via_map and "code" in body):
        fail("INVALID_ARGUMENT")
    query = TrailTeam.objects.select_for_update().filter(
        expires_at__gt=now(),
        plan__lifecycle="confirmed",
        plan__hidden_at=None,
        plan__organizer__is_active=True,
    )
    if public or via_map:
        team = query.filter(plan__uuid=body["plan_id"]).first()
        if not team or (public and not publicly_joinable(team)):
            fail("TEAM_NOT_FOUND", 404)
    else:
        team = query.filter(code=body["code"], code_expires_at__gt=now()).first()
        if not team:
            fail("CODE_EXPIRED", 404)
    plan = team.plan
    room = Room.objects.get(plan=plan)
    # Approving a member changes the room revision, invalidating the public
    # sample. Let that member see the result before the next GPS update.
    if via_map and not discovery.visible(team, room):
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
        entry = team.applications.filter(user=user, expires_at__gt=now()).first()
        if entry and entry.state in ("pending", "rejected"):
            if not entry.via_map or discovery.visible(team, room):
                status = entry.state
        if not replay and body["action"] == "apply" and status != "pending":
            if result["count"] >= plan.max_people:
                fail("TEAM_FULL", 409)
            entry, _ = TrailRequest.objects.update_or_create(
                team=team,
                user=user,
                defaults=dict(
                    uuid=uuid4(),
                    state="pending",
                    public=public,
                    via_map=via_map,
                    expires_at=team.expires_at if public or via_map else team.code_expires_at,
                ),
            )
            notify_trail(team,"applied",[plan.organizer_id],entry=entry)
            status = "pending"
        elif not replay and body["action"] == "withdraw" and status == "pending":
            entry.state = "withdrawn"
            entry.save()
            status = "available"
    return dict(result, status=status)


def finish(team):
    notify_trail(team,"ended",[team.plan.organizer_id,*accepted(team.plan).values_list("user_id",flat=True)])
    discovery.clear(team)
    invalidate(team)
    team.applications.filter(state="pending").update(state="expired")
    team.expires_at = now()
    team.transfer_to = None
    team.save()
    team.plan.lifecycle = "completed"
    team.plan.save(update_fields=["lifecycle"])


def expire_teams():
    for pk in TrailTeam.objects.filter(expires_at__lte=now(), plan__lifecycle="confirmed").values_list(
        "pk", flat=True
    )[:100]:
        with transaction.atomic():
            team = TrailTeam.objects.select_for_update().filter(pk=pk, expires_at__lte=now()).first()
            if team:
                finish(team)


def finish_if_complete(team, room):
    # A member can visit a future team during an unrelated recording.
    if team.day and team.day > today():
        return False
    # A missing report is unknown. A lost GPS fix or a disconnected client never counts.
    if all(
        team.attendance.get(str(uid), {}).get("finished", False)
        for uid in members(room).values_list("user_id", flat=True)
    ):
        finish(team)
        return True
    return False


def attendance(team, room, user, body):
    key = str(user.pk)
    current = team.attendance.get(key, {})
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
    team.attendance[key] = dict(id=activity, finished=done, retired=retired)
    if done:
        if team.day and team.day > today():
            team.attendance[key]["finished"] = False
        from .sharing import revoke_team_lease

        if team.plan.organizer_id == user.pk:
            discovery.clear(team)
            team.save(update_fields=["map_consent"])
        revoke_team_lease(room, user.pk)
        if finish_if_complete(team, room):
            return
    team.save(update_fields=["attendance"])


def mutate(team, user, body):
    action = body["action"]
    plan = team.plan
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
    if team.expires_at <= now():
        if action == "finish_activity":
            return
        fail("TEAM_ENDED", 409)
    if action in ("finish_activity", "resume_activity"):
        attendance(team, room, user, body)
        return
    leader = user.pk == plan.organizer_id
    if action not in ("adopt", "leave", "accept_transfer", "decline_transfer") and not leader:
        fail("LEADER_REQUIRED", 403)
    rows = members(room)
    if action == "map_visibility":
        discovery.change(team, room, body["map_visible"])
    elif action == "edit":
        if "route_version_id" in body:
            fail("INVALID_ARGUMENT")
        configure(team, body)
    elif action in ("publish", "adopt", "clear"):
        if not settings.IM_TRAIL_ROUTES and action != "clear":
            fail("ROUTE_UNAVAILABLE", 409)
        if body.get("route_revision") != team.route_revision:
            fail("ROUTE_CHANGED", 409)
        if action == "adopt":
            if not available_routes().filter(pk=plan.route_version_id).exists():
                fail("ROUTE_UNAVAILABLE", 409)
            key = str(rows.get(user=user).public_uuid)
            if key not in team.adopted:
                team.adopted.append(key)
        else:
            route = None
            if action == "publish":
                route = publishable_route(body.get("route_version_id"))
            if route != plan.route_version:
                team.route_revision += 1
                team.adopted = []
                plan.route_version = route
                plan.save(update_fields=["route_version"])
                notify_trail(team,"route_changed",rows.exclude(user=user).values_list("user_id",flat=True))
    elif action in ("refresh_code", "revoke_code"):
        invalidate(team)
        if action == "refresh_code":
            new_code(team)
    elif action in ("approve", "reject"):
        entry = team.applications.filter(
            uuid=body.get("target_id"), state="pending", expires_at__gt=now()
        ).first()
        if not entry or (
            action == "approve"
            and (
                (entry.public and not publicly_joinable(team))
                or (entry.via_map and not discovery.visible(team, room))
            )
        ):
            fail("REQUEST_EXPIRED", 409)
        if action == "approve":
            if rows.count() >= plan.max_people:
                fail("TEAM_FULL", 409)
            if not entry.user.is_active or entry.user_id in excluded(user):
                fail("CONTACT_UNAVAILABLE", 403)
            join(plan, entry.user)
        entry.state = "accepted" if action == "approve" else "rejected"
        entry.save()
        notify_trail(team,"approved" if action=="approve" else "rejected",[entry.user_id],entry=entry)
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
                finish(team)
                return
            fail("TRANSFER_REQUIRED", 409)
        if action == "transfer":
            team.transfer_to = target.user
            notify_trail(team,"transfer_requested",[target.user_id])
        else:
            participant = accepted(plan).get(user=target.user)
            participant.status = "withdrawn" if action == "leave" else "removed"
            participant.departed_at = now()
            participant.save()
            if action=="remove":
                notify_trail(team,"removed",[target.user_id])
            if team.transfer_to_id == target.user_id:
                team.transfer_to = None
            team.adopted = [a for a in team.adopted if a != str(target.public_uuid)]
            record = team.attendance.get(str(target.user_id), {})
            retired = record.get("retired", [])
            if record.get("id"):
                retired.append(record["id"])
            team.attendance[str(target.user_id)] = {"retired": retired}
            if finish_if_complete(team, room):
                return
    elif action in ("accept_transfer", "decline_transfer"):
        if team.transfer_to_id != user.pk:
            fail("TRANSFER_EXPIRED", 409)
        notify_trail(team,"transfer_resolved",[plan.organizer_id])
        if action == "accept_transfer":
            previous = plan.organizer
            join(plan, previous)
            plan.organizer = user
            plan.save(update_fields=["organizer"])
            accepted(plan).filter(user=user).delete()
            discovery.clear(team)
            invalidate(team)
        team.transfer_to = None
    elif action == "cancel_transfer":
        notify_trail(team,"transfer_resolved",[team.transfer_to_id])
        team.transfer_to = None
    elif action == "rename":
        plan.title = body.get("title", "").strip()
        if not plan.title:
            fail("INVALID_ARGUMENT")
        plan.save(update_fields=["title"])
    elif action == "extend":
        team.expires_at += DAY
        plan.ends_eta = team.expires_at
        plan.save(update_fields=["ends_eta"])
    elif action == "end":
        finish(team)
        return
    else:
        fail("INVALID_ARGUMENT")
    team.save()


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
        lookup = {"team__plan__uuid": body["plan_id"]} if "plan_id" in body else {"team__code": body["code"]}
        if body["action"] != "status" or not TrailRequest.objects.filter(user=user, **lookup).exists():
            cache = caches["map_chat"]
            key = f"trail:join:{user.pk}:{int(now().timestamp()) // 60}"
            cache.add(key, 0, timeout=90)
            if cache.incr(key) > 15:
                fail("RATE_LIMITED", 429)
        return apply(user, body, replay)
    if op == "trailCreate":
        if not replay:
            cache = caches["map_chat"]
            key = f"trail:create:{user.pk}:{int(now().timestamp()) // 60}"
            cache.add(key, 0, timeout=90)
            if cache.incr(key) > 5:
                fail("RATE_LIMITED", 429)
        if replay:
            team = TrailTeam.objects.get(plan__uuid=request.im_receipt.resource_uuid)
        else:
            team = create(user, body)
            if hasattr(request, "im_receipt"):
                request.im_receipt.resource_uuid = team.plan.uuid
                request.im_receipt.save(update_fields=["resource_uuid"])
    else:
        teams = TrailTeam.objects.select_for_update() if op == "trailChange" else TrailTeam.objects
        team = teams.filter(plan__uuid=kwargs["plan_id"]).first()
        if not team:
            fail("TEAM_NOT_FOUND", 404)
        if op == "trailChange" and not replay:
            mutate(team, user, body)
    return snapshot(team, user, leaving=body.get("action") == "leave")
