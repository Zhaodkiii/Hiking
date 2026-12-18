"""Only publish the center of a stable ~250 m cell, while the same leader's lease is live."""

from datetime import timedelta
from itertools import batched
from math import cos, floor, radians

from django.conf import settings
from django.db import transaction
from django.db.models import Count, Exists, OuterRef, Q
from django.utils.timezone import now

from hiking_plans.outings import excluded
from hiking_routes.geometry import distance

from .core import fail, name
from .models import Room, TeamMember, TrailRequest, TrailTeam
from .sharing import CACHE, _owner


def clear(team):
    team.map_consent = None
    team.applications.filter(via_map=True, state="pending").update(state="expired")


@transaction.atomic
def revoke(consent):
    """A delayed stop must not revoke a later opt-in."""
    if consent:
        team = TrailTeam.objects.select_for_update().filter(map_consent=consent).first()
        if team:
            clear(team)
            team.save(update_fields=["map_consent"])


def expire_consents():
    # Do not clear on a membership revision alone. Existing leaders can refresh their point.
    active = TrailTeam.objects.filter(map_consent__isnull=False).values_list(
        "map_consent", "plan__organizer_id"
    )
    for batch in batched(active.iterator(chunk_size=128), 128):
        owners = CACHE.get_many([_owner("team", uid) for _, uid in batch])
        leases = CACHE.get_many(["im:lease:" + sid for sid in owners.values()])
        for consent, uid in batch:
            sid = owners.get(_owner("team", uid))
            lease = leases.get(f"im:lease:{sid}")
            if not lease or lease.get("map_nonce") != consent or lease["reply"]["lease_until"] <= now():
                revoke(consent)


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
    return bool(team.map_consent and any(nonce == team.map_consent for _, nonce, _ in samples([room])))


def change(team, room, enabled):
    if not enabled:
        clear(team)
        return
    current = next(samples([room]), None)
    if not current:
        fail("SHARING_DISABLED", 409)
    if team.map_consent != current[1]:
        clear(team)
        team.map_consent = current[1]


def cell(point):
    # Longitude resolution depends only on the released latitude band, never on the true latitude.
    lat = (min(35999, floor(point["lat"] * 400)) + 0.5) / 400
    columns = max(1, round(360 * 400 * cos(radians(lat))))
    column = floor((point["lon"] + 180) * columns / 360) % columns
    return (column + 0.5) * 360 / columns - 180, lat


def nearby(user, body):
    from .trail import available_routes

    mine = TeamMember.objects.filter(user=user, revoked_at=None).values("room_id")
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
        .exclude(plan__organizer_id__in=excluded(user))
        .select_related(
            "plan__trail_session",
            "plan__organizer",
        )
    )
    results = []
    for rooms in batched(query.iterator(chunk_size=128), 128):
        for room, consent, sample in samples(rooms):
            plan = room.plan
            team = plan.trail_session
            if consent != team.map_consent:
                continue
            lon, lat = cell(sample["point"])
            # Both radius test and ordering use the public cell, preventing distance probing.
            meters = distance((lon, lat), (body["lon"], body["lat"]))
            if meters <= 5000:
                results.append(
                    (
                        meters,
                        team,
                        dict(
                            plan_id=str(plan.uuid),
                            title=plan.title,
                            leader_name=name(plan.organizer),
                            max_people=plan.max_people,
                            lat=lat,
                            lon=lon,
                            sampled_at=sample["sampled_at"],
                            expires_at=min(sample["expires_at"], team.expires_at),
                        ),
                    )
                )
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
