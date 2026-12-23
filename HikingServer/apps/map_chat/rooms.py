from datetime import timedelta
from math import cos, degrees, isfinite, radians

from django.conf import settings
from django.core import signing
from django.db import transaction
from django.db.models import Q
from django.utils.crypto import salted_hmac
from django.utils.timezone import now
from rest_framework.exceptions import ValidationError
from shapely.affinity import scale
from shapely.errors import GEOSException
from shapely.geometry import Point, box, shape
from shapely.ops import nearest_points

from hiking_routes.geometry import EARTH_RADIUS_M, distance
from hiking_routes.guide import GuideImage
from hiking_routes.services import intersects

from .core import (
    Failure,
    author_for,
    blocked_ids,
    fail,
    get_room,
    inbox_for,
    name,
    notify_user,
    other,
    prefs,
    public_author,
    public_avatar,
    validate_write,
    visible_messages,
)
from .models import Inbox, Place, Room, TeamMember


def cursor_args(body, user, scope):
    context = [scope, user.pk, {k: v for k, v in body.items() if k != "cursor"}]

    def encode(value):
        return signing.dumps([context, value], salt="im.page")

    if "cursor" not in body:
        return None, encode
    try:
        old, value = signing.loads(body["cursor"], salt="im.page", max_age=3600)
        if old == context:
            return value, encode
    except signing.BadSignature:
        pass
    fail("CURSOR_EXPIRED", 410)


def page(data, body, user, scope):
    start, encode = cursor_args(body, user, scope)
    start = start or 0
    end = start + body.get("limit", 20)
    selected = list(data[start : end + 1])
    return dict(
        items=selected[: end - start],
        next_cursor=encode(end) if len(selected) > end - start else None,
        server_time=now(),
    )


def title(room, user):
    if room.destination_id:
        return room.destination.name
    if room.plan_id:
        return room.plan.title or "徒步队伍"
    return name(other(room.pair, user))


def read_window(room, stamp):
    """Called after get_room has checked membership and terminal_readable."""
    expiry = stamp + timedelta(hours=24 if room.destination_id else 2)
    if not room.plan_id:
        return False, expiry
    plan = room.plan
    from hiking_plans.presentation import effective_lifecycle
    if effective_lifecycle(plan, stamp) in ("completed", "cancelled", "expired"):
        # The activity deadline ends live features. History has its own renewable grant.
        return True, expiry
    end = plan.meet_at if plan.lifecycle == "scheduled" else plan.ends_eta
    return False, min(expiry, end) if end else expiry


def detail(room, user):
    stamp = now()
    ended, expiry = read_window(room, stamp)
    caps = ["read"]
    reason = "TEAM_ENDED" if ended else None
    if not ended:
        try:
            validate_write(room, user)
        except Failure as e:
            reason = e.code
            if reason == "MUTED":
                caps.append("muted")
    data = dict(
        room_id=str(room.uuid),
        title=title(room, user),
        type=room.type,
        state="read_only" if ended else room.state,
        revision=room.revision,
        timezone=room.timezone,
        capabilities=caps,
        visibility_revision=prefs(user).visibility_revision,
        server_time=stamp,
        read_valid_until=expiry,
        write_valid_until=stamp if ended else min(expiry, stamp + timedelta(seconds=60)),
        event_watermark=str(room.last_seq),
        min_after=str(room.min_after),
    )
    if room.destination_id:
        dest = room.destination
        data.update(
            destination_id=str(dest.uuid),
            places=[
                dict(id=str(p.uuid), name=p.name, point=dict(lon=p.public_lon, lat=p.public_lat))
                for p in Place.objects.filter(room=room, state__in=Place.MENTIONABLE_STATES).order_by(
                    "sort_order", "pk"
                )
            ],
        )
        if dest.active_boundary_id and dest.active_boundary.quality == "verified":
            data["boundary_revision"] = dest.active_boundary.revision
            if room.presence_enabled and settings.IM_PRESENCE:
                caps.append("presence")
            if room.avatar_enabled and settings.IM_AVATARS:
                caps.append("avatar")
    elif room.plan_id:
        plan = room.plan
        data["team_ended"] = ended
        data["team"] = dict(
            plan_id=str(plan.uuid),
            team_kind="plan",
            route_version_id=str(plan.route_version.uuid) if not ended and plan.route_version_id else None,
            membership_epoch=room.member.membership_epoch,
            itinerary_revision=plan.itinerary_revision,
            member_revision=room.member_revision,
            members=[] if ended else [
                public_author(author_for(room, m.user))
                for m in TeamMember.objects.select_related("user").filter(
                    room=room, revoked_at=None, itinerary_revision=plan.itinerary_revision, user__is_active=True
                ).exclude(user_id__in=blocked_ids(user))
            ],
        )
        if not reason:
            if settings.IM_TEAM_LIVE:
                caps.append("team_live")
            if settings.IM_PIN_KEY and plan.route_version_id:
                caps.append("team_pin")
    else:
        from .relationships import peer_state
        data["peer"] = peer_state(room, user, reason)
        reason = data["peer"].get("reason")
    if not reason and settings.IM_TEXT_ENABLED:
        caps.extend(["send", "text"])
        if room.image_enabled and settings.IM_IMAGES:
            caps.append("image")
        if not room.pair_id or not data["peer"]["fold_media"]:
            caps.append("react")
    from .personal import allowed
    actions=["save"]
    can_share="send" in caps and (not room.pair_id or allowed(room))
    can_schedule="send" in caps and allowed(room)
    if "image" in caps:
        actions.append("album")
    if can_share:
        actions.append("resource")
    if can_schedule:
        actions.extend(["forward","schedule"])
    if "team_live" in caps:
        actions.append("team_live")
    if room.plan_id and "send" in caps:
        caps.append("team_card")
        if room.plan.organizer_id==user.pk:
            caps.append("team_card_manage")
            actions.extend(["rally_publish","equipment_manage","notice_publish"])
    data.update(actions=actions,limits=dict(photos_per_send=9 if can_share else 1,photo_bytes=8388608,text_graphemes=500,can_schedule=can_schedule),pinned_cards=[])
    if room.plan_id and not ended:
        from .collaboration import project_card,visible_cards
        data["pinned_cards"]=[project_card(c,user) for c in visible_cards(room,user).filter(
            state="active",pinned=True).order_by("-pk")[:5]]
    return data


def summary(room, user, read, *, inbox=False):
    messages = visible_messages(room, user)
    latest = messages.order_by("-publish_seq").first()
    unread = messages.filter(publish_seq__gt=read).exclude(author__user=user).count()
    return summarize_latest(latest, room, user, unread, inbox)


def summarize_latest(latest, room, user, unread, inbox):
    if not latest:
        return None, None, 0, 0
    preview = latest.body[:80] if latest.body else {
        "team_pin": "[位置]", "image": "[图片]"
    }.get(latest.kind, "[消息]")
    if latest.kind=="album":
        from .models import Media
        preview=f"[图片] {Media.objects.filter(message=latest).count()} 张"
    elif latest.kind=="team_card":
        preview={"checklist":"[装备清单]","rally":"[集合点]","notice":"[重要通知]"}.get((latest.extension or {}).get("kind"),"[队伍]")
    elif latest.kind=="resource":
        preview="[分享]"
    if room.type != "direct" and latest.author_id:
        sender = "我" if inbox and latest.author.user_id == user.pk else name(latest.author.user)
        preview = f"{sender}：{preview}"
    return preview, latest.published_at, unread, latest.publish_seq


def thread_artwork(item, room, user):
    """Only decorate visible, paged rows. Never use private chat attachments as a cover."""
    if room.type == "direct":
        avatar = public_avatar(other(room.pair, user))
        if avatar:
            item.update(avatar)
    elif room.type == "destination" and room.destination.status == "published":
        guide = room.destination.guide
        if isinstance(guide, dict):
            photos, sights = guide.get("photos"), guide.get("sights")
            candidates = list(photos) if isinstance(photos, list) else []
            if isinstance(sights, list):
                candidates.extend(s.get("photo_url") for s in sights if isinstance(s, dict))
            validator = GuideImage()
            for url in candidates:
                if not isinstance(url, str):
                    continue
                try:
                    item["cover_url"] = validator.run_validation(url)
                    break
                except ValidationError:
                    continue
    return item


def thread(room, user, row, skip=False, *, prepared=None, visibility=None):
    if prepared is None:
        preview, latest, unread, seq = summary(room, user, row.last_read_seq, inbox=True)
        first = (visible_messages(room, user).filter(publish_seq__gt=row.last_read_seq)
                 .exclude(author__user=user).order_by("publish_seq").values_list("uuid", flat=True).first()
                 if unread else None)
    else:
        preview, latest, unread, seq, first = prepared
    if skip and row.hidden_until_seq is not None and row.hidden_until_seq >= seq:
        return None
    ended, expiry = read_window(room, now())
    return dict(
        room_id=str(room.uuid),
        type=room.type,
        team_ended=ended,
        title=title(room, user),
        folder=row.folder,
        preview=preview,
        latest_at=latest,
        unread=unread,
        pinned=row.pinned,
        muted=row.muted,
        notification_preference=row.mute_preference,
        first_unread_id=str(first) if first else None,
        latest_seq=str(seq),
        membership_epoch=room.member.membership_epoch if room.plan_id else 0,
        valid_until=expiry,
        followed=row.followed,
        last_read_seq=str(row.last_read_seq),
        visibility_revision=visibility if visibility is not None else prefs(user).visibility_revision,
        revision=row.revision,
    )


def candidate_bounds(bounds):
    w, s, e, n = bounds
    return intersects(bounds, "destination__active_boundary__") | Q(
        destination__active_boundary__min_lon=None,
        destination__center_lon__range=(w, e), destination__center_lat__range=(s, n)
    )


def spatial_candidates(rooms, user, body, bounds):
    window = box(*bounds)
    w, s, e, n = bounds
    if e-w > 2 or n-s > 2:
        fail("ZOOM_IN",422)
    center=((w+e)/2,(s+n)/2)
    hits = []
    rooms = rooms.filter(candidate_bounds(bounds))
    for room in rooms.iterator(chunk_size=100):
        dest = room.destination
        geometry = dest.active_boundary.geometry if dest.active_boundary_id else None
        if geometry:
            try:
                area = shape(geometry)
                if area.geom_type not in {"Polygon", "MultiPolygon"} or area.is_empty or not area.is_valid:
                    continue
                x1, y1, x2, y2 = area.bounds
                if x1 > e or x2 < w or y1 > n or y2 < s or not area.intersects(window):
                    continue
                room.match = "touch" if area.touches(window) else "intersects"
            except (GEOSException, TypeError, ValueError, AttributeError, KeyError):
                continue
        elif (
            dest.center_lon is not None
            and dest.center_lat is not None
            and w <= dest.center_lon <= e
            and s <= dest.center_lat <= n
        ):
            room.match = "center"
        else:
            continue
        point=(dest.center_lon,dest.center_lat)
        meters=distance(center,point) if None not in point else float("inf")
        hits.append(({"intersects":0,"touch":1,"center":2}[room.match],meters,dest.uuid,room))
    hits.sort()
    return page([item[-1] for item in hits],body,user,"bbox")


NEAR_RADIUS_M = 20_000


def near_candidates(rooms, user, body):
    try:
        lon, lat, accuracy = map(float, body["near"].split(","))
    except ValueError:
        fail("INVALID_ARGUMENT")
    if not (-180 <= lon <= 180 and -90 <= lat <= 90 and isfinite(accuracy) and accuracy > 0):
        fail("INVALID_ARGUMENT")

    # Keep the spatial index useful even for a large catalogue. Split windows
    # crossing the date line; a polar cap can cover the whole longitude range.
    delta = degrees(NEAR_RADIUS_M / EARTH_RADIUS_M)
    south, north = max(-90, lat - delta), min(90, lat + delta)
    width = min(180, delta / max(1e-9, cos(radians(abs(lat) + delta))))
    windows = Q()
    for x in (lon, lon - 360, lon + 360):
        west, east = max(-180, x - width), min(180, x + width)
        if west < east:
            windows |= candidate_bounds((west, south, east, north))

    hits = []
    for room in rooms.filter(windows).iterator(chunk_size=100):
        dest = room.destination
        boundary = dest.active_boundary
        inside = False
        if boundary and boundary.geometry:
            try:
                area = shape(boundary.geometry)
                if area.geom_type not in {"Polygon", "MultiPolygon"} or area.is_empty or not area.is_valid:
                    continue
                # Approximate the nearest segment in local metric coordinates
                # (including interior holes), then measure geodesic distance.
                ratio = max(1e-9, cos(radians(lat)))
                edges = scale(area.boundary, xfact=ratio, origin=(0, 0))
                point = Point(lon, lat)
                contained = area.covers(point)
                meters = float("inf")
                for x in (lon, lon - 360, lon + 360):
                    if x < -180 - width or x > 180 + width:
                        continue
                    _, foot = nearest_points(Point(x * ratio, lat), edges)
                    meters = min(meters, distance((lon, lat), (foot.x / ratio, foot.y)))
                if not isfinite(meters) or (not contained and meters > NEAR_RADIUS_M):
                    continue
                # Four decimal places of input add up to eight metres of uncertainty.
                inside = contained and boundary.quality == "verified" and meters > accuracy + 8
                room.distance_m = round(meters, 1)
            except (GEOSException, TypeError, ValueError, AttributeError, KeyError):
                continue
        else:
            if dest.center_lon is None or dest.center_lat is None:
                continue
            meters = distance((lon, lat), (dest.center_lon, dest.center_lat))
            if meters > NEAR_RADIUS_M:
                continue
        room.match = "inside" if inside else "nearby"
        hits.append((not inside, meters, dest.uuid, room))
    hits.sort()
    # Signed pagination cursors are readable. Bind the request without putting
    # the observer's coordinates in a response or a durable receipt.
    query = {**body, "near": salted_hmac("im.near", body["near"]).hexdigest()}
    return page([item[-1] for item in hits], query, user, "near")


def discover(user, body):
    terms = set(body) & {"q", "bbox", "destination_id", "near"}
    if len(terms) != 1:
        fail("INVALID_ARGUMENT")
    term = terms.pop()
    rooms = (
        Room.objects.filter(
            type="destination", destination__status="published", state__in=["open", "read_only"]
        )
        .select_related("destination__active_boundary")
        .order_by("pk")
    )
    if term == "q":
        if not body["q"].strip():
            fail("INVALID_ARGUMENT")
        query=body["q"].strip()
        rooms=rooms.filter(Q(destination__name__icontains=query)|Q(destination__aliases__alias__icontains=query)).distinct()
    elif term == "near":
        result = near_candidates(rooms, user, body)
    elif term == "bbox":
        try:
            w, s, e, n = map(float, body[term].split(","))
        except ValueError:
            fail("INVALID_ARGUMENT")
        if not all(map(isfinite, (w, s, e, n))) or not (-180 <= w < e <= 180 and -90 <= s < n <= 90):
            fail("INVALID_ARGUMENT")
        result = spatial_candidates(rooms, user, body, (w, s, e, n))
    else:
        rooms = rooms.filter(destination__uuid=body[term])
    if term not in {"bbox", "near"}:
        result = page(rooms, body, user, "discover")
    items = []
    for room in result["items"]:
        dest = room.destination
        data = dict(
            room_id=str(room.uuid),
            destination_id=str(dest.uuid),
            title=dest.name,
            region=dest.region_code,
            state=room.state,
            match=getattr(room, "match", term),
        )
        if hasattr(room, "distance_m"):
            data["distance_m"] = room.distance_m
        if dest.active_boundary_id and dest.active_boundary.quality == "verified" and (
            term != "near" or hasattr(room, "distance_m")
        ):
            data["boundary_revision"] = dest.active_boundary.revision
        if user.is_authenticated:
            read = (
                Inbox.objects.filter(room=room, user=user).values_list("last_read_seq", flat=True).first()
                or 0
            )
            preview, latest, unread, _ = summary(room, user, read)
            data["preview"] = dict(unread=unread)
            if latest:
                data["preview"].update(latest_visible_message=preview, published_at=latest)
        items.append(data)
    return {**result, "items": items}


def handle(op, request, body, **kwargs):
    user = request.user
    if op == "discoverRooms":
        return discover(user, body)
    if op == "teamRoom":
        room = Room.objects.filter(plan__uuid=kwargs["plan_id"]).first()
        if not room:
            fail("TEAM_ACCESS_REVOKED", 403)
        return detail(get_room(user, room.uuid), user)
    if op == "getRoom":
        return detail(get_room(user, kwargs["room_id"]), user)
    if op == "inbox":
        rows = (
            Inbox.objects.filter(user=user).select_related("room").order_by("-pinned", "-updated_at", "-id")
        )
        items = []
        matching_rooms = {}
        badge = unread_threads = request_unread = 0
        for row in rows:
            try:
                room = get_room(user, row.room.uuid)
            except Failure:
                continue
            item = thread(room, user, row, skip=True)
            if item:
                if item["folder"] == "main":
                    unread_threads += int(item["unread"] > 0)
                    if not row.muted:
                        badge += item["unread"]
                else:
                    request_unread += item["unread"]
                if (item["folder"] == body.get("folder", "main")
                        and ("type" not in body or body["type"] == item["type"])
                        and (not body.get("unread_only") or item["unread"])):
                    items.append(item)
                    matching_rooms[item["room_id"]] = room
        items.sort(
            key=lambda x: (x["pinned"], x["latest_at"].timestamp() if x["latest_at"] else 0), reverse=True
        )
        result = page(items, body, user, "inbox")
        for item in result["items"]:
            thread_artwork(item, matching_rooms[item["room_id"]], user)
        return dict(**result, badge=badge, unread_threads=unread_threads, request_unread=request_unread)
    with transaction.atomic():
        room = get_room(user, kwargs["room_id"], lock=True)
        row = inbox_for(room, user)
        if not getattr(request, "im_replay", False):
            if "followed" in body and not room.destination_id:
                fail("INVALID_ARGUMENT")
            if body.get("expected_revision", row.revision) != row.revision:
                fail("REVISION_CONFLICT", 409, current_revision=row.revision)
            if room.destination_id and (
                ("followed" in body and row.followed != body["followed"])
                or ("muted" in body and row.mute_preference != ("mute" if body["muted"] else "notify"))
            ):
                row.subscription_after_seq = room.last_seq
                if body.get("followed") is False and "muted" not in body:
                    row.mute_preference = "default"
                    row.muted = False
            if "muted" in body:
                row.mute_preference = "mute" if body["muted"] else "notify"
            previous_read = row.last_read_seq
            if "read_through" in body:
                seq = int(body["read_through"])
                if seq > room.last_seq:
                    fail("INVALID_ARGUMENT")
                visible = (
                    visible_messages(room, user).filter(publish_seq__lte=seq).order_by("-publish_seq").first()
                )
                if visible:
                    row.last_read_seq = max(row.last_read_seq, visible.publish_seq)
            if "hide" in body:
                row.hidden_until_seq = room.last_seq if body["hide"] else None
            for key in ("muted", "pinned", "followed"):
                if key in body:
                    setattr(row, key, body[key])
            if set(body) == {"read_through"} and row.last_read_seq == previous_read:
                return thread_artwork(thread(room, user, row), room, user)
            row.revision += 1
            row.save()
            if row.last_read_seq > previous_read:
                from push_core.sources import read_chat

                read_chat(user.pk, room, row.last_read_seq, previous=previous_read)
            notify_user(user.pk, "inbox.changed", room_id=str(room.uuid))
        return thread_artwork(thread(room, user, row), room, user)
