"""Viewer-specific team membership on live people. No team coordinates are published."""

from datetime import timedelta
from uuid import uuid4

from django.conf import settings
from django.db import transaction
from django.db.models import Count, F, Q
from django.utils.timezone import now

from hiking_plans.models import Participant, Plan
from hiking_plans.presentation import effective_lifecycle

from .core import fail, name
from .models import Author, Room, TeamMember
from .sharing import CACHE, _owner


def clear(team):
    team.map_consent = None
    team.participants.filter(application_source="map", status="pending").update(status="expired")


def _key(plan):
    return f"im:published-team:{plan.map_consent}"


def renew(plan, point):
    # Keep only consent liveness and the leader lease that may revoke it.
    if plan.map_consent and point["uid"] == plan.organizer_id:
        ttl = (point["sampled_at"] + timedelta(minutes=30) - now()).total_seconds()
        CACHE.set(_key(plan), point["session_id"], max(1, int(ttl)))


@transaction.atomic
def stop_sharing(plan_id, user_id, session_id):
    team = Plan.objects.select_for_update().filter(uuid=plan_id, organizer_id=user_id).first()
    if not team or not team.map_consent:
        return
    owner = CACHE.get(_owner("team", user_id))
    if owner and owner != session_id:
        lease = CACHE.get(f"im:lease:{owner}")
        if lease and lease["room"] == str(Room.objects.only("uuid").get(plan=team).uuid):
            return
    if owner == session_id or CACHE.get(_key(team)) == session_id:
        clear(team)
        team.save(update_fields=["map_consent"])


def _leader_sample(team, room):
    if not settings.IM_TEAM_LIVE or room.state != "open" or room.operator_disabled:
        return None
    uid = team.organizer_id
    sid = CACHE.get(_owner("team", uid))
    if not sid:
        return None
    values = CACHE.get_many([f"im:lease:{sid}", f"im:point:{sid}"])
    lease = values.get(f"im:lease:{sid}")
    point = values.get(f"im:point:{sid}")
    stamp = now()
    if (lease and point and lease.get("map_nonce") and lease["kind"] == "team"
            and lease["uid"] == point["uid"] == uid and lease["room"] == str(room.uuid)
            and point["session_id"] == sid and lease["reply"]["lease_until"] > stamp
            and point["expires_at"] > stamp and point["sampled_at"] + timedelta(seconds=120) > stamp
            and point["version"] == room.member_revision and point["room_rev"] == room.revision):
        return point
    return None


def visible(team, room):
    stamp = now()
    return bool(settings.IM_TEAM_LIVE and team.map_consent and room.state == "open"
                and not room.operator_disabled and not team.hidden_at and team.ends_eta > stamp
                and effective_lifecycle(team, stamp) in ("scheduled", "confirmed")
                and CACHE.get(_key(team)))


def change(team, room, enabled):
    if not enabled:
        clear(team)
        return
    current = _leader_sample(team, room)
    if not current:
        fail("SHARING_DISABLED", 409)
    if not team.map_consent:
        team.map_consent = uuid4()
    renew(team, current)


def person_teams(viewer, destination_id, peers, hidden):
    """Project at most one current association per authorized public avatar.

    Never derive a public person from the roster or a private team location.
    Prefer the currently shared team, then a common team, then the most
    recent active team at this destination. Never enumerate future outings.
    """
    from .trail import active_plans, departure_day, trip_zone
    from .team_routes import TeamRecommendation, available_routes

    if not settings.IM_TRAIL_TEAMS or not settings.IM_TEAM_LIVE or not peers:
        return {}
    # Most location updates involve only solo hikers. Avoid joining plans for
    # every subscriber when none of the changed authors currently has a team.
    if not TeamMember.objects.filter(user_id__in=peers, revoked_at=None).exists():
        return {}
    valid = TeamMember.objects.filter(revoked_at=None, itinerary_revision=F("room__plan__itinerary_revision"),
                                      room__state="open", room__operator_disabled=False)
    common = valid.filter(user=viewer).values("room_id")
    entries = list(valid.filter(user_id__in=peers, room__plan__in=active_plans())
                   .filter(Q(room_id__in=common) | Q(room__plan__map_consent__isnull=False))
                   .exclude(room__plan__organizer_id__in=hidden - {viewer.pk})
                   .select_related("room__plan__organizer__hikingprofile").order_by("-joined_at", "-pk"))
    if not entries:
        return {}
    room_ids = {e.room_id for e in entries}
    mine = set(valid.filter(user=viewer, room_id__in=room_ids).values_list("room_id", flat=True))
    enabled = CACHE.get_many({_key(e.room.plan) for e in entries if e.room.plan.map_consent})
    owners = CACHE.get_many([_owner("team", uid) for uid in peers])
    leases = CACHE.get_many([f"im:lease:{sid}" for sid in owners.values()])
    chosen, priorities = {}, {}
    stamp = now()
    for e in entries:
        plan, uid = e.room.plan, e.user_id
        if e.room_id not in mine and (not plan.map_consent or _key(plan) not in enabled):
            continue
        if plan.attendance.get(str(uid), {}).get("finished"):
            continue
        sid = owners.get(_owner("team", uid))
        lease = leases.get(f"im:lease:{sid}")
        sharing = bool(lease and lease["room"] == str(e.room.uuid) and lease["reply"]["lease_until"] > stamp)
        if not sharing and (plan.destination_id != destination_id or not plan.starts_at or
                            departure_day(plan) > stamp.astimezone(trip_zone(plan)).date()):
            continue
        priority = (sharing, e.room_id in mine)
        if uid not in chosen or priority > priorities[uid]:
            chosen[uid], priorities[uid] = e, priority
    if not chosen:
        return {}
    rooms = {e.room_id for e in chosen.values()}
    sizes = dict(valid.filter(room_id__in=rooms, user__is_active=True)
                 .values_list("room_id").annotate(total=Count("pk")))
    links = {(rid, uid): str(aid) for rid, uid, aid in Author.objects.filter(
        room_id__in=rooms & mine, user_id__in=chosen, disabled_at=None
    ).values_list("room_id", "user_id", "public_uuid")}
    applications = dict(Participant.objects.filter(
        Q(status="rejected") | (Q(status="pending") &
                                (Q(application_expires_at=None) | Q(application_expires_at__gt=stamp))),
        user=viewer, plan_id__in={e.room.plan_id for e in chosen.values()},
    ).values_list("plan_id", "status"))
    ids = {e.room.plan_id: e.room.plan.route_version_id for e in chosen.values()}
    ids.update(TeamRecommendation.objects.filter(plan_id__in=ids).values_list("plan_id", "version_id"))
    versions = set(ids.values()) - {None}
    routes = dict(available_routes().filter(pk__in=versions).values_list("pk", "title")) if versions else {}
    result = {}
    for uid, e in chosen.items():
        plan = e.room.plan
        data = dict(plan_id=str(plan.uuid), title=plan.title, leader_name=name(plan.organizer),
                    role="leader" if plan.organizer_id == uid else "member",
                    count=sizes[e.room_id], max_people=plan.max_people,
                    status="member" if e.room_id in mine else applications.get(plan.pk, "available"))
        if (e.room_id, uid) in links:
            data.update(member_id=links[e.room_id, uid], room_id=str(e.room.uuid))
        if ids[plan.pk] in routes:
            data["route_title"] = routes[ids[plan.pk]]
        result[uid] = data
    return result
