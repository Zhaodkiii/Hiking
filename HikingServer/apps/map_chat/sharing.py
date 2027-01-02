"""Only opaque leases and short-lived samples go to the shared cache."""

import logging
import re
import time
from collections import Counter
from datetime import timedelta
from math import ceil, cos, floor, radians
from uuid import uuid4

from django.conf import settings
from django.contrib.auth import get_user_model
from django.core import signing
from django.core.cache import caches
from django.db import transaction
from django.utils.dateparse import parse_datetime
from django.utils.timezone import is_naive, now

from shapely.geometry import Point, shape

from hiking_routes.geometry import distance

from .core import (
    author_for,
    avatar_page,
    blocked_ids,
    fail,
    get_room,
    notify_room,
    public_author,
)
from .models import Area, Author, Restriction, Room

logger = logging.getLogger(__name__)
CACHE = caches["map_chat"]
TTL = {"avatar": 90, "anonymous": 120, "team": 300}
INTERVAL = {"avatar": 60, "anonymous": 30, "team": 60}
POLICY = 1


def _sample(body):
    stamp = parse_datetime(body["sampled_at"])
    if not stamp or is_naive(stamp) or not -10 <= (now() - stamp).total_seconds() <= 60:
        fail("STALE_SAMPLE", 422)
    return stamp


def _boundary(room, revision):
    boundary = room.destination.active_boundary
    if (
        not boundary
        or boundary.quality != "verified"
        or boundary.min_lon is None
        or boundary.revision != revision
    ):
        fail("BOUNDARY_CHANGED", 409)
    return boundary


def _cell(boundary, body, fine):
    key = body["area_key"]
    scale, prefix = (400, "a") if fine else (100, "g")
    if body["accuracy_band"] not in ("good", "fine", "0-50", "50-100", "medium"):
        fail("LOW_ACCURACY", 422)
    if not re.fullmatch(prefix + r":-?\d{1,6}:-?\d{1,6}", key):
        fail("INVALID_AREA", 422)
    _, x, y = key.split(":")
    x, y = int(x), int(y)
    if key != f"{prefix}:{x}:{y}":
        fail("INVALID_AREA", 422)
    west, east = max(boundary.min_lon, x / scale), min(boundary.max_lon, (x + 1) / scale)
    south, north = max(boundary.min_lat, y / scale), min(boundary.max_lat, (y + 1) / scale)
    if west >= east or south >= north:
        fail("OUTSIDE_BOUNDARY", 422)
    return {"lon": (west + east) / 2, "lat": (south + north) / 2}


def _bucket(n):
    for lo, hi in [(5, 9), (10, 19), (20, 29), (30, 49), (50, 99)]:
        if lo <= n <= hi:
            return f"{lo}–{hi}"
    return "100+" if n >= 100 else None


def _index(room, kind):
    return f"im:active:{kind}:{room.pk}"


def _owner(kind, uid):
    return f"im:owner:{kind}:{uid}"


def revoke_team_lease(room, user_id):
    # A concurrent switch to another room must keep its own lease.
    key = _owner("team", user_id)
    sid = CACHE.get(key)
    lease = CACHE.get("im:lease:" + sid) if sid else None
    if lease and lease["room"] == str(room.uuid):
        CACHE.set(f"im:closed:team:{user_id}:{lease['client']}", True, TTL["team"] * 2)
        CACHE.delete_many(["im:lease:" + sid, "im:point:" + sid])
        _remove_point(room, "team", sid)


def _update_index(room, kind, sid, deadline):
    # Callers hold the room row lock. Index values contain no location data.
    index = _index(room, kind)
    ids = {k: v for k, v in CACHE.get(index, {}).items() if v > time.time()}
    ids[sid] = deadline.timestamp()
    CACHE.set(index, ids, TTL[kind] + 10)
    return len(ids)


def _remove_point(room, kind, sid):
    # The point has already been destroyed. Serialize the index with other writers.
    Room.objects.select_for_update().get(pk=room.pk)
    key = _index(room, kind)
    ids = CACHE.get(key, {})
    ids.pop(sid, None)
    CACHE.set(key, ids, TTL[kind] + 10)
    _dirty(room, kind, count=len(ids))


def _live(room, kind, ids=None):
    if ids is None:
        ids = CACHE.get(_index(room, kind), {})
    points = CACHE.get_many([f"im:point:{key}" for key in ids]).values()
    owners = CACHE.get_many([_owner(kind, p["uid"]) for p in points])
    version = room.member_revision if kind == "team" else room.destination.active_boundary_id
    for p in points:
        if (
            owners.get(_owner(kind, p["uid"])) == p["session_id"]
            and p["expires_at"] > now()
            and p["version"] == version
            and p["room_rev"] == room.revision
        ):
            yield p


def _area_label(destination, center, index):
    """Label only a released coarse grid center, never an individual sample."""
    fallback = f"片区 {index}"
    guide = destination.guide
    sights = guide.get("sights") if isinstance(guide, dict) else None
    if destination.status != "published" or not isinstance(sights, list):
        return fallback
    best = None
    for sight in sights:
        if not isinstance(sight, dict):
            continue
        label, lon, lat = sight.get("name"), sight.get("lon"), sight.get("lat")
        if not isinstance(label, str) or not 0 < len(label.strip()) <= 120:
            continue
        if type(lon) not in (int, float) or type(lat) not in (int, float):
            continue
        if not (-180 <= lon <= 180 and -90 <= lat <= 90):
            continue
        meters = distance((center["lon"], center["lat"]), (lon, lat))
        if meters <= 300 and (best is None or meters < best[0]):
            best = (meters, label.strip())
    return best[1] if best else fallback


def _distribution(room):
    stamp = now()
    start = stamp.replace(second=stamp.second // 30 * 30, microsecond=0)
    batch = str(int(start.timestamp()))
    result = dict(
        status="insufficient",
        scope="anonymous",
        batch=batch,
        as_of=start,
        valid_until=start + timedelta(seconds=30),
        areas=[],
    )
    if (
        room.type != "destination"
        or not settings.IM_PRESENCE
        or not room.presence_enabled
        or room.state != "open"
    ):
        return dict(result, status="disabled")
    boundary = room.destination.active_boundary
    if not boundary or boundary.quality != "verified" or boundary.min_lon is None:
        return dict(result, status="unavailable")
    key = f"im:batch:{room.pk}:{room.revision}:{boundary.pk}:{batch}"
    cached = CACHE.get(key)
    if cached:
        return cached
    rows = list(_live(room, "anonymous"))
    counts = Counter(p["area_key"] for p in rows)
    if len(rows) >= 5:
        result.update(status="available", range=_bucket(len(rows)))
        if len(counts) >= 2 and min(counts.values()) >= 5:
            centers = {p["area_key"]: p["center"] for p in rows}
            result["areas"] = [
                dict(
                    id=k,
                    name=_area_label(room.destination, centers[k], i),
                    range=_bucket(counts[k]),
                    center=centers[k],
                )
                for i, k in enumerate(sorted(counts), 1)
            ]
    CACHE.add(key, result, 35)
    return CACHE.get(key, result)


def _preview(user, room, body):
    if room.type != "destination" or not settings.IM_PRESENCE or not room.presence_enabled:
        fail("LOCATION_DISABLED", 403)
    boundary = _boundary(room, body["boundary_revision"])
    stamp = _sample(body)
    _cell(boundary, body, True)
    key = "g:%d:%d" % tuple(int(x) // 4 for x in body["area_key"].split(":")[1:])
    row = next((a for a in _distribution(room)["areas"] if a["id"] == key), None)
    area_id, label, level = None, room.destination.name, "destination"
    if row:
        area, _ = Area.objects.get_or_create(
            room=room,
            boundary_id=boundary.pk,
            area_key=key,
            defaults=dict(name=row["name"], grid_version=1, state="active", public_geometry=row["center"]),
        )
        area_id, label, level = area.pk, row["name"], "area"
    token = signing.dumps(
        [user.pk, room.pk, boundary.pk, stamp.isoformat(), area_id, label, key], salt="chat.preview"
    )
    return dict(
        level=level, label=label, preview_id=token, expires_at=min(now(), stamp) + timedelta(seconds=60)
    )


def resolve_preview(user, room, preview_id):
    try:
        uid, rid, bid, sampled, aid, label, key = signing.loads(preview_id, salt="chat.preview", max_age=60)
    except signing.BadSignature:
        fail("PREVIEW_EXPIRED", 409)
    if (
        uid != user.pk
        or rid != room.pk
        or not settings.IM_PRESENCE
        or not room.presence_enabled
        or room.type != "destination"
        or room.destination.active_boundary_id != bid
        or (aid and not any(a["id"] == key for a in _distribution(room)["areas"]))
    ):
        fail("PREVIEW_EXPIRED", 409)
    return dict(
        level="area" if aid else "destination",
        area_id=aid,
        label=label,
        boundary_id=bid,
        sampled_at=_sample({"sampled_at": sampled}),
        consent_at=now(),
        policy_version=POLICY,
    )


def _check(room, kind, user, body):
    if room.state != "open" or room.operator_disabled:
        fail("SHARING_DISABLED", 403)
    if kind == "team":
        if not settings.IM_TEAM_LIVE:
            fail("SHARING_DISABLED", 403)
        plan = room.plan
        from hiking_plans.presentation import effective_lifecycle
        if effective_lifecycle(plan, now()) not in ("scheduled", "confirmed") or not plan.ends_eta:
            fail("OUTSIDE_WINDOW", 403)
        if body and plan.attendance.get(str(user.pk), {}).get("finished"):
            fail("OUTSIDE_WINDOW", 403)
        if body and (
            body["member_revision"] != room.member_revision
            or body.get("itinerary_revision", plan.itinerary_revision) != plan.itinerary_revision
        ):
            fail("MEMBERSHIP_CHANGED", 409)
    else:
        if room.type != "destination" or not (
            settings.IM_AVATARS and room.avatar_enabled
            if kind == "avatar"
            else settings.IM_PRESENCE and room.presence_enabled
        ):
            fail("SHARING_DISABLED", 403)
        if body:
            _boundary(room, body["boundary_revision"])
        elif (
            not room.destination.active_boundary_id or room.destination.active_boundary.quality != "verified"
        ):
            fail("BOUNDARY_CHANGED", 409)
        if (
            kind == "avatar"
            and Restriction.objects.filter(
                user=user, kind="avatar", revoked_at=None, ends_at__gt=now()
            ).exists()
        ):
            fail("RESTRICTED", 403)


def _hidden_authors(user, kind, user_ids):
    if kind in ("team", "avatar"):
        from hiking_plans.outings import excluded
        hidden = excluded(user)
    else:
        hidden = blocked_ids(user)
    if kind == "avatar":
        hidden = set(hidden) | set(
            Restriction.objects.filter(kind="avatar", revoked_at=None, ends_at__gt=now(),
                                       user_id__in=user_ids).values_list(
                "user_id", flat=True
            )
        )
        hidden.add(user.pk)
    return hidden


def visible_avatar_counts(user, rooms):
    """Only count verified, non-expired shares. No public profile or coordinate serialization."""
    indexes = CACHE.get_many([_index(room, "avatar") for room in rooms]) if rooms else {}
    active = {}
    for room in rooms:
        sessions = indexes.get(_index(room, "avatar"))
        if sessions:
            users = {p["uid"] for p in _live(room, "avatar", sessions)}
            if users:
                active[room.pk] = users
    if not active:
        return {}
    users = set.union(*active.values())
    # The viewer must also be allowed to read avatar sharing.
    hidden = _hidden_authors(user, "avatar", users)
    if Restriction.objects.filter(user=user, kind="avatar", revoked_at=None, ends_at__gt=now()).exists():
        return {}
    authors = Author.objects.filter(
        room_id__in=active, disabled_at=None, user__is_active=True, user_id__in=users - hidden,
    ).values_list("room_id", "user_id")
    return Counter(room for room, uid in authors if uid in active[room])


def _visible_authors(room, user, kind, points):
    hidden = _hidden_authors(user, kind, [p["uid"] for p in points])
    authors = {
        a.user_id: a
        for a in Author.objects.filter(
            room=room, disabled_at=None, user__is_active=True, user_id__in=[p["uid"] for p in points]
        ).select_related("user__hikingprofile")
    }
    return hidden, authors


def live_owner(user, sid, kind, *, publishing=False):
    """Use the same lease and visibility rules without generating portraits or outing cards."""
    lease = CACHE.get("im:lease:" + sid)
    if (not settings.IM_ENABLED or kind not in ("avatar", "team") or not lease
            or lease["kind"] != kind or lease["reply"]["lease_until"] <= now()):
        return None
    room = get_room(user, lease["room"])
    _check(room, kind, user, None)
    if kind == "team":
        from .models import TeamMember
        if (room.plan.attendance.get(str(lease["uid"]), {}).get("finished")
                or not TeamMember.objects.filter(room=room, user_id=lease["uid"], revoked_at=None,
                    membership_epoch=lease.get("member_epoch"), itinerary_revision=room.plan.itinerary_revision).exists()):
            return None
    points = list(_live(room, kind, [sid]))
    if not points or points[0]["uid"] != lease["uid"]:
        return None
    uid = lease["uid"]
    if publishing:
        return uid if user.pk == uid else None
    hidden, authors = _visible_authors(room, user, kind, points)
    return uid if uid in authors and uid not in hidden else None


def _snapshot(room, user, kind, ids=None):
    return _project_snapshot(room, user, kind, list(_live(room, kind, ids)))


def _project_snapshot(room, user, kind, points):
    version = (
        dict(member_revision=room.member_revision)
        if kind == "team"
        else dict(revision=int(time.time() * 1000))
    )
    # No authors or locations to resolve on an empty delta. Membership and
    # permission checks run before projection, including for empty snapshots.
    if not points:
        return dict(items=[], server_time=now(), **version)
    hidden, authors = _visible_authors(room, user, kind, points)
    portraits = avatar_page((a.user for uid, a in authors.items() if uid not in hidden), viewer=user)
    # Resolve looks per viewer, never in the shared location cache.
    looks = {}
    if peers := set(authors) - hidden:
        from hiking_routes.profiles import visible_profiles
        looks = dict(visible_profiles(user).filter(user_id__in=peers).values_list("user_id", "plaza_look"))
        if user.pk in peers and user.pk not in looks:
            from hiking_routes.models import HikingProfile
            looks[user.pk] = HikingProfile.objects.filter(user=user).values_list("plaza_look", flat=True).first()
    invitations = {}
    teams = {}
    if kind == "avatar" and room.destination_id and peers:
        from .discovery import person_teams
        teams = person_teams(user, room.destination_id, peers, hidden)
        from hiking_plans.outings import Outing, solo_data, today
        # A position lease alone does not authorize a contact request.
        eligible = Outing.objects.filter(
            destination_id=room.destination_id, day=today(), user_id__in=peers - teams.keys(),
            visible=True, invites=True,
        ).select_related("destination", "user__hikingprofile", "route_version")
        from hiking_plans.direct_pairs import active
        if eligible:
            paired = {uid for pair in active().filter(destination_id=room.destination_id, day=today())
                      .values_list("sender_id", "recipient_id") for uid in pair}
            invitations = {row.user_id: solo_data(row, user, portraits) for row in eligible if row.user_id not in paired}
    items = []
    for row in points:
        uid = row["uid"]
        if uid in hidden or uid not in authors:
            continue
        fields = {k: v for k, v in row.items() if k not in ("uid", "version", "room_rev")}
        if looks.get(uid):
            fields["look"] = looks[uid]
        if uid in teams:
            fields["team"] = teams[uid]
        elif uid in invitations:
            fields["outing"] = invitations[uid]
        items.append(dict(fields, author=public_author(authors[uid], portraits)))
    return dict(items=items, server_time=now(), **version)


def search_radius(body):
    # Rounding a fix to 0.01° displaces it by at most 787 m. The recording
    # client checks the final 5 km locally without sending the original GPS fix.
    return 5800 if body.get("rounded") else 5000


def nearby_avatars(user, body):
    """Only public destination shares. Team locations always require membership."""
    if not settings.IM_AVATARS:
        fail("SHARING_DISABLED", 403)
    if Restriction.objects.filter(user=user, kind="avatar", revoked_at=None, ends_at__gt=now()).exists():
        fail("RESTRICTED", 403)
    lon, lat = body["lon"], body["lat"]
    radius = search_radius(body)
    dy = radius / 110_000
    dx = dy / max(1e-9, cos(radians(min(90, abs(lat) + dy))))
    rooms = Room.objects.filter(
        type="destination", state="open", avatar_enabled=True, operator_disabled=False,
        destination__status="published", destination__active_boundary__quality="verified",
        destination__active_boundary__min_lat__lte=lat + dy,
        destination__active_boundary__max_lat__gte=lat - dy,
    ).select_related("destination__active_boundary").defer("destination__active_boundary__geometry")
    if abs(lon) + dx < 180:
        rooms = rooms.filter(destination__active_boundary__min_lon__lte=lon + dx,
                             destination__active_boundary__max_lon__gte=lon - dx)
    candidates = list(rooms)
    indexes = CACHE.get_many([_index(room, "avatar") for room in candidates])
    results = []
    for room in candidates:
        ids = indexes.get(_index(room, "avatar"))
        if not ids:
            continue
        # Filter before loading profiles, then apply the same per-viewer
        # permissions as GET rooms/{id}/avatar-shares/.
        points, distances = [], {}
        for point in _live(room, "avatar", ids):
            center = point["center"]
            meters = distance((center["lon"], center["lat"]), (lon, lat))
            if meters <= radius:
                points.append(point)
                distances[point["session_id"]] = meters
        for avatar in _project_snapshot(room, user, "avatar", points)["items"]:
            results.append((distances[avatar["session_id"]], dict(room_id=str(room.uuid), avatar=avatar)))
    results.sort(key=lambda pair: (pair[0], pair[1]["avatar"]["session_id"]))
    return dict(items=[item for _, item in results[:100]], server_time=now())


def _dirty(room, kind, *, count):
    if kind == "anonymous":
        return
    # One wake-up per window across workers. Clients read the latest index
    # at the trailing edge, so simultaneous uploads cannot mask one another.
    delay = 5 if count > 32 else 0
    if delay and not CACHE.add(f"im:batch:{room.pk}:{kind}", 1, delay):
        return
    if kind == "team":
        notify_room(room, "team.position_changed", member_revision=room.member_revision, batch_delay=delay)
    else:
        notify_room(room, "avatar.changed", revision=int(time.time() * 1000), batch_delay=delay)


def position_changes(room, user, previous):
    kind = {"team": "team", "destination": "avatar"}.get(room.type)
    if not kind:
        fail("ROOM_UNAVAILABLE", 403)
    _check(room, kind, user, None)
    revision = (room.revision, room.member_revision if kind == "team" else room.destination.active_boundary_id)
    reset = previous is None or previous[0] != revision
    before = {} if reset else previous[1]
    # Monotone per-lease sample deadline acts as a version. No coordinates or
    # author details are retained by the subscription between sends.
    stamp = time.time()
    index = {sid: end for sid, end in CACHE.get(_index(room, kind), {}).items() if end > stamp}
    changed = {sid for sid, end in index.items() if before.get(sid) != end}
    visible = set() if reset else previous[2]
    page = _snapshot(room, user, kind, changed)
    sent = {row["session_id"] for row in page["items"]}
    removed = (visible - index.keys()) | ((visible & changed) - sent)
    return kind, page, reset, sorted(removed), (revision, index, (visible - removed) | sent)


def ensure_map_nonce(lease):
    """Bind discovery to this lease, without ever granting public visibility."""
    if lease["kind"] == "team" and not lease.get("map_nonce"):
        lease["map_nonce"] = uuid4()


@transaction.atomic
def handle(op, request, body, **kwargs):
    user = request.user
    if op == "avatarNearby":
        return nearby_avatars(user, body)
    if op in ("presence", "previewLocation"):
        room = get_room(user, kwargs["room_id"])
        return _distribution(room) if op == "presence" else _preview(user, room, body)
    kind = (
        "team"
        if op.startswith("team") or op == "positions"
        else "avatar" if op.startswith("avatar") else "anonymous"
    )
    read = op in ("avatars", "positions")
    if not read:
        get_user_model().objects.select_for_update().get(pk=user.pk)
    sid = str(kwargs.get("session_id", ""))
    lease = CACHE.get("im:lease:" + sid) if sid else None
    owner = _owner(kind, user.pk)
    if sid and not lease and op.endswith("Stop"):
        if kind == "team":
            from .discovery import stop_sharing
            stop_sharing(kwargs["plan_id"], user.pk, sid)
        return {"ok": True}
    if sid and (not lease or lease["uid"] != user.pk or lease["kind"] != kind):
        fail("SESSION_EXPIRED", 404)
    rid = kwargs.get("room_id") or body.get("room_id") or (lease and lease["room"])
    if kind == "team":
        rid = Room.objects.filter(plan__uuid=kwargs["plan_id"]).values_list("uuid", flat=True).first()
    if not rid or (lease and str(rid) != lease["room"]):
        fail("ROOM_NOT_FOUND", 404)
    if op.endswith("Stop"):
        if kind in ("avatar", "team"):
            # Suppress out-of-order retransmissions of the stopped start request.
            CACHE.set(f"im:closed:{kind}:{user.pk}:{lease['client']}", True, TTL[kind] * 2)
        if kind == "team":
            from .discovery import stop_sharing
            stop_sharing(kwargs["plan_id"], user.pk, sid)
        if CACHE.get(owner) == sid:
            CACHE.delete(owner)
        CACHE.delete_many(["im:lease:" + sid, "im:point:" + sid])
        room = Room.objects.filter(uuid=rid).first()
        if room:
            _remove_point(room, kind, sid)
        return {"ok": True}
    room = get_room(user, rid, lock=not read)
    _check(room, kind, user, body if not read else None)
    if read:
        return _snapshot(room, user, kind)
    current = CACHE.get(owner)
    trail = room.plan if kind == "team" else None
    if op.endswith("Start"):
        if body["policy_version"] != POLICY:
            fail("POLICY_CHANGED", 409)
        # Mobile JWTs identify a trusted installation independently of the process.
        # Keep legacy clients without an installation on the existing takeover path.
        installation = None
        if kind == "team" and request.auth:
            from accounts.models import AccountDeviceSession
            from accounts.services.device_session_service import DeviceSessionService

            claims = DeviceSessionService._claims_from_validated_token(request.auth)
            if claims.get("device_session_id"):
                installation = AccountDeviceSession.objects.filter(
                    pk=claims["device_session_id"], user=user, status=AccountDeviceSession.Status.ACTIVE,
                    trusted_device__is_revoked=False,
                ).values_list("trusted_device_id", flat=True).first()
        previous = CACHE.get("im:lease:" + current) if current else None
        if previous and (
            previous["reply"]["lease_until"] <= now()
            or (previous["room"] == str(rid) and previous["room_rev"] != room.revision)
        ):
            previous = None
        if previous and previous["client"] == str(body["client_session_id"]) and previous["room"] == str(rid):
            if previous.get("installation") is not None and previous["installation"] != installation:
                fail("SESSION_CONFLICT", 409)
            return previous["reply"]
        if kind in ("avatar", "team") and CACHE.get(f"im:closed:{kind}:{user.pk}:{body['client_session_id']}"):
            fail("STALE_SESSION", 409)
        same_installation = (
            installation is not None and previous is not None
            and previous.get("installation") == installation
        )
        if previous and not body["takeover"] and not same_installation:
            if kind == "team":
                reason = "other_device" if installation and previous.get("installation") else "unknown_device"
                logger.warning("im.team sharing_conflict reason=%s", reason)
            fail("SESSION_CONFLICT", 409)
        if current:
            if previous and kind in ("avatar", "team"):
                CACHE.set(f"im:closed:{kind}:{user.pk}:{previous['client']}", True, TTL[kind] * 2)
            CACHE.delete_many(["im:lease:" + current, "im:point:" + current])
            if previous:
                prior = Room.objects.filter(uuid=previous["room"]).first()
                if prior:
                    _remove_point(prior, kind, current)
        sid = str(uuid4())
        # Old app versions promised a fixed maximum. Only a start without a
        # duration opts in to sliding renewal; no fresh sample means no renewal.
        renewable = kind == "avatar" and "duration_minutes" not in body
        if renewable:
            end = now() + timedelta(seconds=TTL[kind])
        else:
            end = now() + timedelta(minutes=body.get("duration_minutes", 720))
        if kind == "team":
            if trail and "duration_minutes" not in body:
                end = trail.ends_eta
            else:
                end = min(end, room.plan.ends_eta)
        reply = dict(
            session_id=sid,
            generation=int(time.time() * 1000),
            lease_until=end,
            interval_seconds=INTERVAL[kind],
        )
        if kind=="team":
            reply.update(server_time=now(),sample_ttl_seconds=TTL[kind])
        lease = dict(
            uid=user.pk,
            kind=kind,
            room=str(rid),
            client=str(body["client_session_id"]),
            reply=reply,
            renewable=renewable,
            boundary_revision=body.get("boundary_revision"),
            seq=-1,
            room_rev=room.revision,
        )
        if trail:
            lease["installation"] = installation
            if body.get("map_visible") and trail.organizer_id == user.pk and not trail.map_consent:
                trail.map_consent = uuid4()
                trail.save(update_fields=["map_consent"])
            ensure_map_nonce(lease)
            lease["member_epoch"] = room.member.membership_epoch
            lease["follow_window"] = "duration_minutes" not in body
        # A crashed client cannot monopolize an account until the outer consent deadline.
        seconds = min(TTL[kind], max(1, ceil((end - now()).total_seconds())))
        CACHE.set("im:lease:" + sid, lease, seconds)
        CACHE.set(owner, sid, seconds)
        return reply
    if (
        current != sid
        or body["generation"] != lease["reply"]["generation"]
        # Team changes invalidate old markers. Existing members may send a NEW fix
        # after fetching the current member_revision, but re-joining must start a new lease.
        or (room.revision != lease["room_rev"] and (
            not trail or lease.get("member_epoch") != room.member.membership_epoch
        ))
        or int(body["seq"]) <= lease["seq"]
    ):
        fail("STALE_SESSION", 409)
    if lease.get("boundary_revision") is not None and body["boundary_revision"] != lease["boundary_revision"]:
        fail("BOUNDARY_CHANGED", 409)
    stamp = _sample(body)
    if "stamp" in lease and stamp <= lease["stamp"]:
        fail("STALE_SAMPLE", 409)
    end = lease["reply"]["lease_until"]
    if trail and lease.get("follow_window"):
        end = trail.ends_eta
    if end <= now():
        fail("SESSION_EXPIRED", 409)
    if lease.get("renewable"):
        end = now() + timedelta(seconds=TTL[kind])
    expires = min(stamp + timedelta(seconds=TTL[kind]), end)
    if expires <= now():
        fail("SESSION_EXPIRED", 409)
    point = dict(session_id=sid, uid=user.pk, sampled_at=stamp, expires_at=expires, room_rev=room.revision)
    if kind == "team":
        p = body["point"]
        if not (
            -180 <= p["lon"] <= 180
            and -90 <= p["lat"] <= 90
            and 0 < body["accuracy_m"] <= 100
            and 0 <= body.get("progress", 0) <= 1
            and 0 <= body.get("heading_deg", 0) < 360
        ):
            fail("INVALID_POINT", 422)
        point.update(
            version=room.member_revision,
            **{
                k: body[k]
                for k in ("point", "accuracy_m", "heading_deg", "progress", "stationary")
                if k in body
            },
        )
    else:
        boundary = _boundary(room, body["boundary_revision"])
        if kind == "avatar":
            if body["accuracy_band"] not in ("good", "fine", "0-50", "50-100", "medium"):
                fail("LOW_ACCURACY", 422)
            center = body["point"]
            lon, lat = center["lon"], center["lat"]
            if not (-180 <= lon <= 180 and -90 <= lat <= 90):
                fail("INVALID_POINT", 422)
            if not shape(boundary.geometry).covers(Point(lon, lat)):
                fail("OUTSIDE_BOUNDARY", 422)
            key = f"a:{floor(lon * 400)}:{floor(lat * 400)}"
        else:
            center = _cell(boundary, body, False)
            key = body["area_key"]
        point.update(
            version=boundary.pk,
            center=center,
            area_key=key,
            label=room.destination.name + "附近",
        )
    if kind != "anonymous":
        author = author_for(room, user)
    lease["reply"]["lease_until"] = end
    # Leases can outlive the server process that created them. Repair only
    # after an authenticated, fresh update passed the normal session checks.
    if trail:
        ensure_map_nonce(lease)
    lease.update(seq=int(body["seq"]), stamp=stamp, room_rev=room.revision)
    remaining = min(TTL[kind], max(1, ceil((end - now()).total_seconds())))
    CACHE.set("im:lease:" + sid, lease, remaining)
    CACHE.set(owner, sid, remaining)
    CACHE.set("im:point:" + sid, point, max(1, ceil((expires - now()).total_seconds())))
    count = _update_index(room, kind, sid, stamp + timedelta(seconds=TTL[kind]))
    if trail and trail.map_consent:
        from .discovery import renew
        renew(trail, point)
    _dirty(room, kind, count=count)
    result = dict(accepted=True, expires_at=expires, lease_until=end)
    if kind == "avatar":
        result["own_avatar"] = dict(
            session_id=sid, author=public_author(author, avatar_page([user], viewer=user)), area_key=point["area_key"],
            center=point["center"], label=point["label"], sampled_at=stamp, expires_at=expires,
        )
    return result
