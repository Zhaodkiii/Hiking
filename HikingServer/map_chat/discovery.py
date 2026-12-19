"""Publish coarse team markers while map consent and a recent position exist."""

from datetime import timedelta
from math import cos, floor, radians

from uuid import uuid4

from django.conf import settings
from django.db import transaction
from django.db.models import Count, Exists, OuterRef, Q
from django.utils.timezone import now

from hiking_plans.outings import excluded
from hiking_routes.geometry import distance

from .core import fail, name
from .models import Room, TeamMember, TrailRequest, TrailTeam
from .sharing import CACHE, _live, _owner


def clear(team):
    team.map_consent = None
    team.applications.filter(via_map=True, state="pending").update(state="expired")


RETENTION = timedelta(minutes=30)
LIVE = timedelta(minutes=2)


def marker_key(consent, user_id):
    return f"im:team-map:{consent}:{user_id}"


def remember(team, point):
    if not team.map_consent:
        return
    lon, lat = cell(point["point"])
    if point["uid"] == team.plan.organizer_id:
        CACHE.set(f"im:team-map-leader:{team.map_consent}", point["session_id"],
                  max(1, int((team.expires_at - now()).total_seconds())))
    CACHE.set(
        marker_key(team.map_consent, point["uid"]),
        dict(lon=lon, lat=lat, sampled_at=point["sampled_at"], session_id=point["session_id"]),
        int(RETENTION.total_seconds()),
    )


@transaction.atomic
def stop_sharing(plan_id, user_id, session_id):
    team = TrailTeam.objects.select_related("plan").select_for_update().filter(plan__uuid=plan_id).first()
    if not team or not team.map_consent:
        return
    key = marker_key(team.map_consent, user_id)
    marker = CACHE.get(key)
    owner = CACHE.get(_owner("team", user_id))
    if owner and owner != session_id:
        active = CACHE.get(f"im:lease:{owner}")
        if active and active["room"] == str(Room.objects.only("uuid").get(plan=team.plan).uuid):
            return
        owner = None
    last_session = marker["session_id"] if marker else None
    if user_id == team.plan.organizer_id:
        last_session = CACHE.get(f"im:team-map-leader:{team.map_consent}", last_session)
    if not owner and last_session != session_id:
        return
    CACHE.delete(key)
    if team.plan.organizer_id == user_id:
        clear(team)
        team.save(update_fields=["map_consent"])


def marker_for(team, room, blocked=()):
    if not (team.map_consent and settings.IM_TEAM_LIVE and room.state == "open"
            and not room.operator_disabled and team.plan.lifecycle == "confirmed"
            and not team.plan.hidden_at and team.expires_at > now()):
        return None

    leader = team.plan.organizer_id
    leader_live = next(samples([room]), None)
    if leader_live:
        point = leader_live[2]
        lon, lat = cell(point["point"])
        return dict(lon=lon, lat=lat, sampled_at=point["sampled_at"], location_source="leader")

    stamp = now()
    last = CACHE.get(marker_key(team.map_consent, leader))
    if last and stamp - last["sampled_at"] < RETENTION:
        return dict(lon=last["lon"], lat=last["lat"], sampled_at=last["sampled_at"], location_source="leader")

    members = set(TeamMember.objects.filter(room=room, revoked_at=None, user__is_active=True)
                  .exclude(user_id__in=blocked).values_list("user_id", flat=True))
    members.discard(leader)
    live = max((p for p in _live(room, "team")
                if p["uid"] in members and stamp - p["sampled_at"] < LIVE),
               key=lambda p: (p["sampled_at"], p["uid"]), default=None)
    if live:
        lon, lat = cell(live["point"])
        return dict(lon=lon, lat=lat, sampled_at=live["sampled_at"], location_source="member")

    recent = max((p for p in CACHE.get_many([marker_key(team.map_consent, uid) for uid in members]).values()
                  if stamp - p["sampled_at"] < RETENTION),
                 key=lambda p: (p["sampled_at"], p["session_id"]), default=None)
    if recent:
        return dict(lon=recent["lon"], lat=recent["lat"], sampled_at=recent["sampled_at"], location_source="member")
    return None


def samples(rooms):
    owners = CACHE.get_many([_owner("team", room.plan.organizer_id) for room in rooms])
    values = CACHE.get_many([f"im:{kind}:{sid}" for sid in owners.values() for kind in ("lease", "point")])
    for room in rooms:
        uid = room.plan.organizer_id
        sid = owners.get(_owner("team", uid))
        lease = values.get(f"im:lease:{sid}")
        point = values.get(f"im:point:{sid}")
        stamp = now()
        if (
            settings.IM_TEAM_LIVE
            and room.state == "open"
            and not room.operator_disabled
            and lease
            and point
            and lease.get("map_nonce")
            and lease["kind"] == "team"
            and lease["uid"] == point["uid"] == uid
            and lease["room"] == str(room.uuid)
            and point["session_id"] == sid
            and lease["reply"]["lease_until"] > stamp
            and point["expires_at"] > stamp
            and point["sampled_at"] + timedelta(seconds=120) > stamp
            and point["version"] == room.member_revision
            and point["room_rev"] == room.revision
        ):
            yield room, lease["map_nonce"], point


def visible(team, room):
    return marker_for(team, room) is not None


def change(team, room, enabled):
    if not enabled:
        clear(team)
        return
    current = next(samples([room]), None)
    if not current:
        fail("SHARING_DISABLED", 409)
    if not team.map_consent:
        team.map_consent = uuid4()
    remember(team, current[2])


def cell(point):
    # Longitude resolution depends only on the released latitude band, never on the true latitude.
    lat = (min(35999, floor(point["lat"] * 400)) + 0.5) / 400
    columns = max(1, round(360 * 400 * cos(radians(lat))))
    column = floor((point["lon"] + 180) * columns / 360) % columns
    return (column + 0.5) * 360 / columns - 180, lat


def nearby(user, body):
    from .trail import available_routes

    mine = TeamMember.objects.filter(user=user, revoked_at=None).values("room_id")
    blocked = excluded(user)
    query = (
        Room.objects.filter(
            plan__trail_session__map_consent__isnull=False,
            plan__trail_session__expires_at__gt=now(),
            plan__organizer__is_active=True,
            plan__hidden_at=None,
            plan__lifecycle="confirmed",
            state="open",
            operator_disabled=False,
        )
        .exclude(pk__in=mine)
        .exclude(plan__organizer_id__in=blocked)
        .select_related(
            "plan__trail_session",
            "plan__organizer",
        )
    )
    results = []
    for room in query.iterator(chunk_size=128):
        plan = room.plan
        team = plan.trail_session
        marker = marker_for(team, room, blocked)
        if not marker:
            continue
        meters = distance((marker["lon"], marker["lat"]), (body["lon"], body["lat"]))
        if meters <= 5000:
            results.append((
                meters,
                team,
                dict(
                    marker,
                    plan_id=str(plan.uuid),
                    title=plan.title,
                    leader_name=name(plan.organizer),
                    max_people=plan.max_people,
                    expires_at=min(marker["sampled_at"] + RETENTION, team.expires_at),
                ),
            ))
    selected = sorted(results, key=lambda row: (row[0], row[1].pk))[:100]
    if not selected:
        return dict(items=[])
    pending = TrailRequest.objects.filter(
        team_id=OuterRef("pk"), user=user, state="pending", expires_at__gt=now()
    )
    teams = (
        TrailTeam.objects.filter(pk__in=[t.pk for _, t, _ in selected])
        .annotate(
            pending=Exists(pending),
            size=Count(
                "plan__participants",
                filter=Q(plan__participants__status="accepted", plan__participants__user__is_active=True),
            ),
        )
        .in_bulk()
    )
    titles = dict(
        available_routes()
        .filter(pk__in=[t.plan.route_version_id for _, t, _ in selected])
        .values_list("pk", "title")
    )
    items = []
    for _, team, item in selected:
        row = teams.get(team.pk)
        if not row or row.map_consent != team.map_consent or item["expires_at"] <= now():
            continue
        item.update(count=row.size + 1, pending=row.pending)
        if team.plan.route_version_id in titles:
            item["route_title"] = titles[team.plan.route_version_id]
        items.append(item)
    return dict(items=items)
