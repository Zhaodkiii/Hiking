"""Private, time-limited playback samples. No public route or permanent photo grant."""
import json
import math
import zlib
from datetime import timedelta

from django.db import transaction
from django.db.models import F, Q
from django.utils.timezone import now
from map_chat.core import name
from map_chat.models import Block, TeamMember
from rest_framework import serializers

from common.exceptions import APIError
from common.response import success_response

from .models import CrewReplay, HikingActivity
from .storage import sign_get
from .views import PrivateJSONView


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
    plan = serializers.UUIDField()
    grant = serializers.UUIDField()
    look = serializers.DictField(child=serializers.IntegerField(min_value=0, max_value=64))
    finished = serializers.BooleanField()
    points = serializers.ListField(max_length=30000, child=serializers.ListField(
        child=serializers.FloatField(), min_length=5, max_length=5))
    markers = Marker(many=True, max_length=128)

    def validate_look(self, value):
        limits = dict(hair=2, hat=3, coat=5, gear=3, skill=5, style=6)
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


def unpack(row):
    return json.loads(zlib.decompress(row.samples)) if row.samples else []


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
        samples = unpack(row)
        last = samples[-1][0] if samples else 0
        if not row.finished:
            samples.extend(p for p in data["points"] if p[0] > last and p[0] >= member.joined_at.timestamp())
            if len(samples) > 30000:
                raise APIError("CREW_FULL", status_code=400)
            row.samples = zlib.compress(json.dumps(samples, separators=(",", ":")).encode(), 1)
            row.markers = [m for m in data["markers"] if m["time"] >= member.joined_at.timestamp()]
            row.finished = data["finished"]
            row.version += 1
            row.save()
        return success_response({"last": samples[-1][0] if samples else 0})

    def get(self, request, activity_id):
        mine, peers = visible(request.user, activity_id)
        if not mine:
            return success_response({"items": [], "active": False})
        known = set(request.query_params.get("known", "").split(","))
        items = []
        for row in peers:
            key = str(row.activity.uuid)
            item = dict(id=key, name=row.nickname, version=row.version, finished=row.finished, look=row.look)
            if f"{key}:{row.version}" not in known:
                floor = mine.member.joined_at.timestamp()
                item.update(points=[p for p in unpack(row) if p[0] >= floor],
                            markers=[m for m in row.markers if m["time"] >= floor])
            items.append(item)
        return success_response({"items": items, "active": True, "look": mine.look})

    @transaction.atomic
    def delete(self, request, activity_id):
        activity = HikingActivity.objects.select_for_update().filter(uuid=activity_id, owner=request.user).first()
        if activity:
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
            upload = row.activity.uploads.filter(client_file_uuid=photo, purpose="activity_photo", file__isnull=False).first()
            if upload:
                return success_response({"url": sign_get(upload, preview_thumbnail=True, ttl=60)})
        raise APIError("FILE_NOT_FOUND", status_code=404)
