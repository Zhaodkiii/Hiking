"""Private, time-limited playback samples. No public route or permanent photo grant."""
import logging
import math
from datetime import timedelta

from django.conf import settings
from django.core import signing
from django.db import transaction
from django.db.models import F, Q
from django.utils.timezone import now
from map_chat.core import name
from map_chat.models import Block, TeamMember
from rest_framework import serializers

from common.exceptions import APIError
from common.oss_direct import bucket_for_upload
from common.response import success_response

from .crew_storage import direct_key, pack, unpack
from .live import Blob
from .models import CrewReplay, HikingActivity
from .storage import sign_get
from .views import PrivateJSONView

log = logging.getLogger(__name__)


class Marker(serializers.Serializer):
    title = serializers.CharField(max_length=100, allow_blank=True)
    time = serializers.FloatField(min_value=1)
    lat = serializers.FloatField(min_value=-90, max_value=90)
    lon = serializers.FloatField(min_value=-180, max_value=180)
    photos = serializers.ListField(child=serializers.UUIDField(), max_length=9)
    group = serializers.BooleanField(default=False)

    def validate(self, attrs):
        if not all(math.isfinite(attrs[k]) for k in ("lat", "lon", "time")):
            raise serializers.ValidationError("Invalid marker")
        return {**attrs, "photos": list(map(str, attrs["photos"]))}


class Append(serializers.Serializer):
    blob = Blob(required=False)
    first = serializers.FloatField(required=False, min_value=1)
    receipt = serializers.CharField(required=False, max_length=2048)
    plan = serializers.UUIDField()
    grant = serializers.UUIDField()
    look = serializers.DictField(child=serializers.IntegerField(min_value=0, max_value=64))
    finished = serializers.BooleanField()
    points = serializers.ListField(max_length=30000, child=serializers.ListField(
        child=serializers.FloatField(), min_length=5, max_length=5))
    markers = Marker(many=True, max_length=128)

    def validate_look(self, value):
        limits = {"hair": 2, "hat": 3, "coat": 5, "gear": 3, "skill": 5, "style": 6}
        return {k: min(value.get(k, 0), v) for k, v in limits.items()}

    def validate_points(self, points):
        prev = 0
        ceiling = now().timestamp() + 300
        for row in points:
            t, lat, lon, alt, segment = row
            if not (all(map(math.isfinite, row)) and prev < t <= ceiling and abs(lat) <= 90
                    and abs(lon) <= 180 and abs(alt) <= 20000 and 0 <= segment < 1000000):
                raise serializers.ValidationError("Invalid timed fix")
            prev = t
        return points


def visible(user, activity_id):
    items = CrewReplay.objects.filter(
        revoked=False, expires__gt=now(), activity__deleted_at=None,
        member__revoked_at=None, member__user__is_active=True,
        member__room__state__in=("open", "read_only"), member__room__plan__hidden_at=None,
        epoch=F("member__membership_epoch"), itinerary=F("member__room__plan__itinerary_revision"),
        member__itinerary_revision=F("itinerary"),
    ).select_related("member", "activity")
    mine = items.filter(activity__owner=user, activity__uuid=activity_id).first()
    if not mine:
        return None, []
    blocked = Block.objects.filter(Q(actor=user) | Q(target=user))
    others = (items.filter(member__room_id=mine.member.room_id)
              .exclude(member__user=user).exclude(member__user_id__in=blocked.values("actor_id"))
              .exclude(member__user_id__in=blocked.values("target_id")).order_by("-pk"))
    return mine, others


class CrewView(PrivateJSONView):
    @transaction.atomic
    def post(self, request, activity_id):
        form = Append(data=request.data)
        form.is_valid(raise_exception=True)
        data = form.validated_data
        member = TeamMember.objects.select_related("room__plan").filter(
            room__plan__uuid=data["plan"], room__state__in=("open", "read_only"),
            room__plan__hidden_at=None, user=request.user, revoked_at=None,
            itinerary_revision=F("room__plan__itinerary_revision")).first()
        if not member:
            raise APIError("CREW_UNAVAILABLE", status_code=403)
        activity, _ = HikingActivity.objects.select_for_update().get_or_create(
            uuid=activity_id, defaults={"owner": request.user})
        if activity.owner_id != request.user.pk or activity.deleted_at:
            raise APIError("CREW_UNAVAILABLE", status_code=403)
        row = CrewReplay.objects.filter(activity=activity).first()
        if not row:
            if member.room.state != "open":
                raise APIError("CREW_CLOSED", status_code=403)
            row = CrewReplay(activity=activity, member=member, epoch=member.membership_epoch,
                             itinerary=member.itinerary_revision, grant=data["grant"],
                             nickname=name(request.user)[:120], look=data["look"],
                             expires=now() + timedelta(days=7))
        if (row.revoked or row.grant != data["grant"] or row.member_id != member.pk
                or row.epoch != member.membership_epoch or row.itinerary != member.itinerary_revision
                or row.expires <= now()):
            raise APIError("CREW_UNAVAILABLE", status_code=403)
        if "blob" in data:
            return publish_direct(row, data)
        if row.direct:
            raise APIError("CREW_FORMAT", status_code=409)
        if row.samples and not row.sample_count:
            legacy = unpack(row)
            row.sample_count = len(legacy)
            row.last_stamp = legacy[-1][0] if legacy else 0
        if not row.finished:
            batch = [p for p in data["points"] if p[0] > row.last_stamp and p[0] >= member.joined_at.timestamp()]
            row.sample_count += len(batch)
            if row.sample_count > 30000:
                raise APIError("CREW_FULL", status_code=400)
            if batch:
                row.last_stamp = batch[-1][0]
            if data["finished"]:
                row.finished_at = now()
            markers = [m for m in data["markers"] if m["time"] >= member.joined_at.timestamp()]
            if row.pk and not batch and not data["finished"] and markers == row.markers:
                return success_response({"last": row.last_stamp})
            row.markers = markers
            row.finished = data["finished"]
            row.version += 1
            row.save()
            if batch:
                row.chunks.create(end=row.last_stamp, samples=pack(batch))
        return success_response({"last": row.last_stamp})

    def get(self, request, activity_id):
        mine, peers = visible(request.user, activity_id)
        if not mine:
            return success_response({"items": [], "active": False})
        known = set(request.query_params.get("known", "").split(","))
        cursors = {}
        for token in known:
            parts = token.split(":")
            if len(parts) == 3:
                try:
                    stamp = float(parts[2])
                    if math.isfinite(stamp) and stamp >= 0:
                        cursors[parts[0]] = (int(parts[1]), stamp)
                except ValueError:
                    pass
        items = []
        for row in peers:
            if row.direct:
                if "blob" not in row.direct or row.direct["first"] < mine.member.joined_at.timestamp():
                    continue
            elif not row.sample_count and not row.samples:
                # Consent alone cannot be played. Never present a disconnected draft as a teammate.
                continue
            # Cloud activity timestamps can lag behind the private replay registration.
            if row.finished_at and row.finished_at.timestamp() < mine.direct.get("first", 0):
                continue
            if mine.finished_at and mine.finished_at.timestamp() < row.direct.get("first", 0):
                continue
            if (
                mine.activity.started_at
                and row.activity.ended_at
                and row.activity.ended_at < mine.activity.started_at
            ):
                continue
            if (
                mine.activity.ended_at
                and row.activity.started_at
                and row.activity.started_at > mine.activity.ended_at
            ):
                continue
            key = str(row.activity.uuid)
            item = {
                "id": key,
                "name": row.nickname,
                "version": row.version,
                "finished": row.finished,
                "look": row.look,
                "expires": row.expires.timestamp(),
            }
            version, after = cursors.get(key, (-1, 0))
            if version != row.version and f"{key}:{row.version}" not in known:
                if row.direct:
                    meta = row.direct
                    url = bucket_for_upload(settings.ALIYUN_OSS_BUCKET).sign_url(
                        "GET", direct_key(row, meta["slot"]), 60, slash_safe=True,
                        params={"response-cache-control": "private, no-store"})
                    item["link"] = dict(url=url, sha=meta["blob"]["sha"], size=meta["blob"]["size"])
                    items.append(item)
                    continue
                if 0 < version < row.version:
                    item["base"] = version
                else:
                    after = 0
                floor = mine.member.joined_at.timestamp()
                try:
                    points = unpack(row, after)
                except Exception:
                    if not row.archived:
                        raise
                    # An unavailable cold object must not block the current live team.
                    log.exception("Unable to load crew archive %s", row.pk)
                    continue
                item.update(
                    points=[p for p in points if p[0] >= floor],
                    markers=[m for m in row.markers if m["time"] >= floor],
                )
            items.append(item)
        return success_response({"items": items, "active": True, "look": mine.look})

    @transaction.atomic
    def delete(self, request, activity_id):
        activity = HikingActivity.objects.select_for_update().filter(uuid=activity_id, owner=request.user).first()
        if activity:
            row = CrewReplay.objects.filter(activity=activity).first()
            if row:
                row.chunks.all().delete()
            CrewReplay.objects.filter(activity=activity).update(
                revoked=True, markers=[], samples=b"", look={}, nickname="")
        return success_response({"ok": True})


class CrewPhoto(PrivateJSONView):
    def get(self, request, activity_id, peer, photo):
        mine, peers = visible(request.user, activity_id)
        for row in peers:
            if row.activity.uuid != peer or not any(
                str(photo) in m["photos"] and m["time"] >= mine.member.joined_at.timestamp() for m in row.markers
            ):
                continue
            upload = row.activity.uploads.filter(
                Q(file_uuid=photo) | Q(client_file_uuid=photo), purpose="activity_photo", file__isnull=False
            ).first()
            if upload:
                return success_response({"url": sign_get(upload, preview_thumbnail=True, ttl=60)})
        raise APIError("FILE_NOT_FOUND", status_code=404)


def publish_direct(row, data):
    # Alternate slots so an unfinished PUT never replaces the currently published file.
    blob, first = data["blob"], data.get("first", 0)
    if (not math.isfinite(first) or first < row.member.joined_at.timestamp()
            or first > now().timestamp() + 300 or data["points"] or blob["size"] > 8 << 20):
        raise APIError("CREW_FORMAT", status_code=400)
    if row.finished:
        return success_response({"last": 0})
    # Consent can be registered before the first GPS fix. Remember the allocated
    # slots even if the app exits after PUT and before acknowledging the upload.
    if not row.direct and not row.sample_count:
        row.direct = {"pending": True}
        row.save()
    if row.direct.get("blob") == blob and not data["finished"]:
        return success_response({"last": 0})
    slot = 1 - row.direct.get("slot", 1)
    proof = [row.pk, row.version, blob, first, data["finished"]]
    salt = "hiking.crew.put.v1"
    if "receipt" not in data:
        headers = {"Content-Type": "application/gzip", "Content-MD5": blob["md5"],
                   "Content-Length": str(blob["size"]), "x-oss-object-acl": "private"}
        url = bucket_for_upload(settings.ALIYUN_OSS_BUCKET).sign_url(
            "PUT", direct_key(row, slot), 60, headers=headers, slash_safe=True,
            additional_headers=["content-length"])
        return success_response(dict(url=url, headers=headers, receipt=signing.dumps(proof, salt=salt)))
    try:
        if signing.loads(data["receipt"], salt=salt, max_age=150) != proof:
            raise signing.BadSignature()
    except signing.BadSignature:
        raise APIError("CREW_RECEIPT", status_code=409)
    row.direct = dict(slot=slot, first=first, blob=blob)
    row.markers = [m for m in data["markers"] if m["photos"] and m["time"] >= first]
    row.finished = data["finished"]
    if row.finished:
        row.finished_at = now()
    row.version += 1
    row.save()
    return success_response({"last": 0})
