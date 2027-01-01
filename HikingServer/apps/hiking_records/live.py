"""Independent avatar and team leases gate the same live recording. Activity coordinates and images stay in OSS."""

import base64
import math
from datetime import timedelta

from django.conf import settings
from django.core import signing
from django.db import transaction
from django.db.models import Q
from django.utils.timezone import now
from map_chat import sharing
from map_chat.core import Failure
from rest_framework import serializers

from common.exceptions import APIError
from common.oss_direct import bucket_for_upload
from common.response import success_response

from .models import HikingActivity
from .storage import sign_get
from .views import PrivateJSONView

FILES = {
    "track": ("track.json.gz", "application/gzip", 64 << 20),
    "markers": ("markers.json", "application/json", 4 << 20),
}
SALT = "hike.live.put"


def key(activity, kind):
    return f"hiking/{settings.HIKING_OSS_ENV}/private/activities/{activity.uuid}/live/{FILES[kind][0]}"


class Blob(serializers.Serializer):
    size = serializers.IntegerField(min_value=1, max_value=64 << 20)
    sha = serializers.RegexField(r"\A[0-9a-f]{64}\Z")
    md5 = serializers.RegexField(r"\A[A-Za-z0-9+/]{22}==\Z")


class Summary(serializers.Serializer):
    status = serializers.ChoiceField(choices=["recording", "paused"])
    distance = serializers.FloatField(min_value=0)
    ascent = serializers.FloatField(min_value=0)
    altitude = serializers.FloatField(allow_null=True, required=False)
    seconds = serializers.IntegerField(min_value=0)
    count = serializers.IntegerField(min_value=0, max_value=10000)
    photos = serializers.ListField(child=serializers.UUIDField(), max_length=2000)
    route = serializers.CharField(max_length=256, allow_blank=True)
    reference = serializers.UUIDField(required=False, allow_null=True)

    def validate(self, data):
        if any(isinstance(v, float) and not math.isfinite(v) for v in data.values()):
            raise serializers.ValidationError("INVALID_STATS")
        return {
            **data,
            "photos": list(map(str, data["photos"])),
            "reference": str(data["reference"]) if data.get("reference") else None,
        }


class Update(serializers.Serializer):
    session = serializers.UUIDField(required=False)
    team_session = serializers.UUIDField(required=False)
    track = Blob(required=False)
    markers = Blob(required=False)
    receipt = serializers.CharField(required=False, max_length=2048)
    summary = Summary(required=False)


def visible(user, sid, kind, publishing=False):
    try:
        return sharing.live_owner(user, sid, kind, publishing=publishing)
    except Failure:
        return None


def current(user, sid):
    activity = (
        HikingActivity.objects.filter(
            Q(live_session=sid) | Q(live_team_session=sid), sync_revision=0, deleted_at=None, live_at__gt=now() - timedelta(minutes=15)
        )
        .order_by("-live_at")
        .first()
    )
    if activity:
        kind = "team" if str(activity.live_team_session) == str(sid) else "avatar"
        if visible(user, str(sid), kind) == activity.owner_id:
            return activity


class LiveWrite(PrivateJSONView):
    def delete(self, request, activity_id):
        scope = request.query_params.get("scope", "all")
        if scope not in ("avatar", "team", "all"):
            raise APIError("INVALID_ARGUMENT", status_code=400)
        fields = {}
        if scope != "team":
            fields["live_session"] = None
        if scope != "avatar":
            fields["live_team_session"] = None
        HikingActivity.objects.filter(owner=request.user, uuid=activity_id).update(**fields)
        return success_response({"ok": True})

    @transaction.atomic
    def post(self, request, activity_id):
        form = Update(data=request.data)
        form.is_valid(raise_exception=True)
        body = form.validated_data
        sid = body.get("session")
        team_sid = body.get("team_session")
        if not sid and not team_sid:
            raise APIError("INVALID_ARGUMENT", status_code=400)
        for kind, session in (("avatar", sid), ("team", team_sid)):
            if session and visible(request.user, str(session), kind, True) != request.user.pk:
                raise APIError("SESSION_EXPIRED", status_code=403)
        activity, _ = HikingActivity.objects.select_for_update().get_or_create(
            uuid=activity_id, defaults={"owner": request.user}
        )
        if (
            activity.owner_id != request.user.pk
            or activity.sync_revision
            or activity.deleted_at
            or activity.uploads.filter(purpose="activity_track").exists()
        ):
            raise APIError("ACTIVITY_UNAVAILABLE", status_code=409)
        blobs = {k: body[k] for k in FILES if k in body}
        if not blobs:
            raise APIError("INVALID_ARGUMENT", status_code=400)
        proof = [str(activity_id), str(sid), blobs]
        if team_sid:
            proof.append(str(team_sid))
        if "receipt" not in body:
            # Revoke removed audiences before issuing write access to shared object keys.
            if activity.live_session != sid or activity.live_team_session != team_sid:
                if activity.live_session != sid:
                    activity.live_session = None
                if activity.live_team_session != team_sid:
                    activity.live_team_session = None
                activity.save(update_fields=["live_session", "live_team_session"])
            grants = {}
            if not activity.live_at:
                # Remember a first PUT even if the client never acknowledges it.
                activity.live_at = now()
                activity.save(update_fields=["live_at"])
            for kind, blob in blobs.items():
                _, mime, limit = FILES[kind]
                if blob["size"] > limit:
                    raise APIError("FILE_TOO_LARGE", status_code=413)
                if activity.live_summary.get(kind) == blob:
                    continue
                headers = {
                    "Content-Type": mime,
                    "Content-MD5": blob["md5"],
                    "Content-Length": str(blob["size"]),
                    "x-oss-object-acl": "private",
                }
                url = bucket_for_upload(settings.ALIYUN_OSS_BUCKET).sign_url(
                    "PUT",
                    key(activity, kind),
                    60,
                    headers=headers,
                    slash_safe=True,
                    additional_headers=["content-length"],
                )
                grants[kind] = {"url": url, "headers": headers}
            return success_response({"receipt": signing.dumps(proof, salt=SALT), "grants": grants})
        try:
            valid = signing.loads(body["receipt"], salt=SALT, max_age=150) == proof
        except signing.BadSignature:
            valid = False
        if not valid or "summary" not in body:
            raise APIError("INVALID_RECEIPT", status_code=400)
        for field, session in (("live_session", sid), ("live_team_session", team_sid)):
            if session:
                HikingActivity.objects.filter(owner=request.user, **{field: session}).exclude(
                    pk=activity.pk).update(**{field: None})
            setattr(activity, field, session)
        activity.live_at = now()
        activity.live_summary = {**blobs, "stats": body["summary"]}
        activity.save(update_fields=["live_session", "live_team_session", "live_at", "live_summary"])
        return success_response({"ok": True})


class LiveView(PrivateJSONView):
    def get(self, request, session_id):
        activity = current(request.user, session_id)
        if not activity:
            return success_response({"available": False})
        data = activity.live_summary
        stats = dict(data["stats"])
        stats["photos"] = len(stats["photos"])
        links = {}
        for kind in FILES:
            if kind in data:
                links[kind] = {
                    "sha": data[kind]["sha"],
                    "size": data[kind]["size"],
                    "url": bucket_for_upload(settings.ALIYUN_OSS_BUCKET).sign_url(
                        "GET",
                        key(activity, kind),
                        60,
                        slash_safe=True,
                        params={"response-cache-control": "private, no-store"},
                    ),
                }
        return success_response(
            {
                "available": True,
                "activity": activity.uuid,
                "updated": activity.live_at.timestamp(),
                "summary": stats,
                **links,
            }
        )


class LivePhoto(PrivateJSONView):
    def get(self, request, session_id, file_id):
        activity = current(request.user, session_id)
        if activity and str(file_id) in activity.live_summary["stats"]["photos"]:
            photo = (
                activity.uploads.select_related("activity", "file")
                .filter(file_uuid=file_id, purpose="activity_photo", file__isnull=False)
                .first()
            )
            if photo:
                return success_response({"url": sign_get(photo, preview_thumbnail=True, ttl=60)})
        raise APIError("FILE_NOT_FOUND", status_code=404)


def archive_track(upload):
    """Seal matching bytes behind a write-once key, outside any live PUT grant."""
    from oss2.exceptions import OssError

    from common.oss_direct import worker_bucket

    from .services import complete_upload

    if upload.file_id or upload.purpose != "activity_track":
        return upload
    blob = upload.activity.live_summary.get("track", {})
    if (blob.get("sha"), blob.get("md5"), blob.get("size")) != (
        upload.sha256,
        upload.content_md5,
        upload.size_bytes,
    ):
        return upload
    bucket = worker_bucket(upload.bucket)
    etag = base64.b64decode(upload.content_md5).hex().upper()
    try:
        bucket.copy_object(
            upload.bucket,
            key(upload.activity, "track"),
            upload.final_key,
            headers={
                "x-oss-copy-source-if-match": f'"{etag}"',
                "x-oss-forbid-overwrite": "true",
                "x-oss-object-acl": "private",
            },
        )
    except OssError as exc:
        if exc.status in (404, 412):
            return upload  # latest local fix differs, or staging file expired
        if exc.status != 409:
            raise APIError("OSS_UNAVAILABLE", status_code=503) from None
        # The first copy may have succeeded even if its response was lost.
        if bucket.head_object(upload.final_key).etag.upper() != etag:
            raise APIError("FILE_VERIFICATION_FAILED", status_code=422)
    return complete_upload(upload.owner, upload.uuid)
