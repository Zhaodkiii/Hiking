"""Single-object OSS authorizations. No generic file-owner access to staging or derivatives."""

import logging
from datetime import timedelta
from hashlib import sha256
from io import BytesIO
from uuid import uuid4

import oss2
from django.conf import settings
from django.db import transaction
from django.utils.timezone import now
from PIL import Image, ImageOps, UnidentifiedImageError

from hiking_records.storage import bucket_for_upload

from .core import Failure, fail, get_room, visible_messages
from .messages import publish, remove
from .models import Media, Message, Pair, Room
from .relationships import check_capacity, unrestricted


def bucket():
    return bucket_for_upload(settings.ALIYUN_OSS_BUCKET)


def source_key(direct=False):
    prefix = "direct" if direct else "staging"
    return f"hiking/im/{prefix}/{uuid4().hex}"


def bind_direct(media):
    # Never publish a broken link for an abandoned grant. No image download or content inspection.
    if media.state == "allocated":
        try:
            bucket().head_object(media.source_key)
        except oss2.exceptions.NotFound:
            fail("OBJECT_NOT_UPLOADED", 409)
    elif media.state != "uploaded":
        fail("MEDIA_NOT_UPLOADED", 409)
    media.display_key = media.thumb_key = media.source_key
    media.state = media.phase = "ready"


def allow_new_image(request, room):
    if not settings.IM_IMAGES or not room.image_enabled or not settings.IM_TEXT_ENABLED:
        fail("IMAGE_DISABLED", 403)
    if settings.IM_REQUIRE_MEDIA_V2 and request.headers.get("X-IM-Media-Protocol") != "2":
        fail("IMAGE_UPDATE_REQUIRED", 403)


def response(media, issue=False):
    expired = media.message_id is None and media.state in ("allocated", "uploaded") and media.expires_at <= now()
    data = dict(
        media_id=str(media.uuid),
        state="expired" if expired else media.state,
        phase="purge" if expired else media.phase,
        expires_at=media.expires_at,
        retryable=not expired and media.state in ("allocated", "uploaded", "processing"),
    )
    if media.failure_code:
        data["reason_code"] = media.failure_code
    if media.message_id:
        data["message_id"] = str(media.message.uuid)
    if issue and media.state == "allocated":
        ttl = min(300, int((media.expires_at - now()).total_seconds()))
        if ttl <= 0:
            fail("MEDIA_EXPIRED", 410)
        headers = {
            "Content-Type": media.mime,
            "x-oss-object-acl": "private",
            "x-oss-forbid-overwrite": "true",
        }
        url = bucket().sign_url("PUT", media.source_key, ttl, headers=headers, slash_safe=True)
        data["upload"] = dict(
            method="PUT",
            url=url,
            headers=headers,
            expires_at=now() + timedelta(seconds=ttl),
            max_bytes=media.byte_count,
        )
    return data


def link(user, media_id, variant):
    result = dict(media_id=str(media_id), variant=variant, available=False)
    media = Media.objects.filter(uuid=media_id, state="ready", message__isnull=False).first()
    if not media:
        return result
    try:
        room = get_room(user, media.room.uuid)
    except Failure:
        return result
    if not visible_messages(room, user).filter(pk=media.message_id).exists():
        return result
    if room.pair_id and media.owner_id != user.pk and not unrestricted(room.pair):
        return result
    key = media.thumb_key if variant == "thumb" else media.display_key
    if key:
        params = {}
        if key.startswith("hiking/im/direct/"):
            size = 320 if variant == "thumb" else 2048
            params["x-oss-process"] = f"image/resize,m_lfit,w_{size},h_{size},limit_1/format,jpg"
        result.update(
            available=True,
            resource_rev=media.generation,
            read_valid_until=min(media.message.expires_at, now()+timedelta(minutes=5)),
            url=bucket().sign_url("GET", key, 60, slash_safe=True, params=params),
            expires_at=now() + timedelta(seconds=60),
        )
    return result


def handle(op, request, body, **kwargs):
    user = request.user
    if op == "getLink":
        return link(user, kwargs["media_id"], body["variant"])
    if op == "batchLinks":
        return dict(items=[link(user, mid, "thumb") for mid in body["media_ids"]])
    if op == "allocateMedia":
        room = get_room(user, kwargs["room_id"], write=True, lock=True)
        allow_new_image(request, room)
        if body["mime"] not in ("image/jpeg", "image/png"):
            fail("UNSUPPORTED_MEDIA_TYPE", 415)
        existing = Media.objects.filter(owner=user, client_media_id=body["client_media_id"]).first()
        if existing:
            if (existing.room_id != room.pk or existing.sha256 != body["sha256"]
                    or existing.mime != body["mime"] or existing.source != body["source"]
                    or existing.byte_count != body["bytes"]):
                fail("CLIENT_ID_CONFLICT", 409)
            return response(existing, True)
        if room.pair_id:
            check_capacity(room.pair,user)
        if (
            Media.objects.filter(
                owner=user, state__in=["allocated", "uploaded", "processing"], expires_at__gt=now()
            ).count()
            >= 8
        ):
            fail("TOO_MANY_UPLOADS", 429)
        direct = "width" in body and "height" in body
        item = Media.objects.create(
            room=room,
            owner=user,
            client_media_id=body["client_media_id"],
            mime=body["mime"],
            byte_count=body["bytes"],
            sha256=body["sha256"],
            source=body["source"],
            source_key=source_key(direct),
            width=body.get("width"), height=body.get("height"),
            state="allocated",
            phase="direct" if direct else "awaiting_upload",
            expires_at=now() + timedelta(minutes=15),
        )
        return response(item, True)
    media = Media.objects.filter(owner=user, uuid=kwargs["media_id"]).first()
    if not media:
        fail("MEDIA_NOT_FOUND", 404)
    if op == "abortMedia":
        with transaction.atomic():
            media = Media.objects.select_for_update().get(pk=media.pk)
            if media.message_id:
                fail("MEDIA_BOUND", 409)
            if media.state in ("cancelled", "expired"):
                return response(media)
            media.state = "cancelled"
            media.phase = "purge"
            media.expires_at = now()
            media.generation += 1
            media.save()
            return response(media)
    room = get_room(user, media.room.uuid, write=op in ("renewMedia", "completeMedia"))
    if op == "mediaStatus":
        return response(media)
    if not media.message_id:
        allow_new_image(request, room)
        if room.pair_id:
            check_capacity(room.pair, user)
    elif not room.image_enabled or not settings.IM_IMAGES:
        fail("IMAGE_DISABLED", 403)
    if op == "completeMedia" and body["checksum"] != media.sha256:
        fail("CHECKSUM_MISMATCH", 422)
    if media.expires_at <= now() and media.state in ("allocated", "uploaded", "expired"):
        fail("MEDIA_EXPIRED", 410)
    if media.state != "allocated":
        return response(media)
    generation = media.generation
    try:
        head = bucket().head_object(media.source_key)
    except oss2.exceptions.NotFound:
        head = None
    media = Media.objects.select_for_update().get(pk=media.pk)
    if media.state != "allocated" or media.generation != generation:
        return response(media)
    if media.expires_at <= now():
        fail("MEDIA_EXPIRED", 410)
    if head is None:
        if op == "completeMedia":
            fail("OBJECT_NOT_UPLOADED", 409)
        if not request.im_replay:
            media.source_key = source_key(media.phase == "direct")
            media.generation += 1
            media.save()
        return response(media, True)
    if head.content_length != media.byte_count or head.content_type != media.mime or not head.etag:
        fail("FILE_VERIFICATION_FAILED", 422)
    media.etag = head.etag
    media.object_version = head.headers.get("x-oss-version-id")
    media.state = "uploaded"
    media.phase = "processing" if media.message_id else "uploaded"
    media.save()
    if media.message_id:
        enqueue(media)
    return response(media), 202 if op == "completeMedia" else 200


def enqueue(media):
    from .tasks import process_media

    transaction.on_commit(lambda: process_media.delay(media.pk, media.generation), robust=True)


def verify(media, oss):
    params = {"versionId": media.object_version} if media.object_version else {}
    obj = oss.get_object(media.source_key, headers={"If-Match": media.etag}, params=params)
    try:
        data = obj.read(media.byte_count + 1)
    finally:
        obj.close()
    if len(data) != media.byte_count or sha256(data).hexdigest() != media.sha256:
        fail("FILE_VERIFICATION_FAILED", 422)
    try:
        with Image.open(BytesIO(data)) as image:
            if (
                image.width * image.height > 24000000
                or image.get_format_mimetype() != media.mime
                or getattr(image, "n_frames", 1) > 1
            ):
                fail("INVALID_IMAGE", 422)
            image = ImageOps.exif_transpose(image).convert("RGB")
            image.info.clear()
            files = []
            for size in (2048, 320):
                image.thumbnail((size, size), Image.Resampling.LANCZOS)
                stream = BytesIO()
                image.save(stream, "JPEG", quality=85)
                files.append((stream.getvalue(), image.size))
    except (UnidentifiedImageError, Image.DecompressionBombError, OSError, ValueError, SyntaxError):
        fail("INVALID_IMAGE", 422)
    return files


def cleanup_objects(oss, keys):
    for key in keys:
        try:
            oss.delete_object(key)
        except Exception:
            logging.getLogger(__name__).warning("IM derivative cleanup deferred to bucket lifecycle")


def process(pk, generation):
    """Drain pre-direct uploads from older clients."""
    with transaction.atomic():
        media = (
            Media.objects.select_for_update()
            .filter(pk=pk, generation=generation, state="uploaded", message__isnull=False)
            .first()
        )
        if not media or media.expires_at <= now():
            return
        media.state = "processing"
        media.save()
    oss = bucket()
    writes = []
    error = None
    try:
        display, thumb = verify(media, oss)
        for content, _ in (display, thumb):
            key = f"hiking/im/rendered/{uuid4().hex}.jpg"
            # Track before PUT so a lost success response still runs compensating DELETE.
            writes.append(key)
            oss.put_object(
                key, content, headers={"Content-Type": "image/jpeg", "x-oss-object-acl": "private",
                                       "Cache-Control": "private, no-store"}
            )
    except Failure as exc:
        error = exc.code
    except Exception:
        cleanup_objects(oss, writes)
        # Keep the verified source for the next lease. Never log provider payloads.
        logging.getLogger(__name__).warning("IM media task deferred pending retry")
        return
    keep = False
    try:
        with transaction.atomic():
            room = media.room
            if room.pair_id:
                Pair.objects.select_for_update().get(pk=room.pair_id)
            room = Room.objects.select_for_update().get(pk=room.pk)
            message = Message.objects.select_for_update().filter(pk=media.message_id, state="pending").first()
            media = (
                Media.objects.select_for_update()
                .filter(pk=pk, generation=generation, state="processing")
                .first()
            )
            if not media or not message:
                return
            if (
                media.expires_at <= now()
                or not media.owner.is_active
                or not room.image_enabled
                or not settings.IM_IMAGES
            ):
                error = "MEDIA_UNAVAILABLE"
            if not error:
                try:
                    with transaction.atomic():
                        publish(message)
                except Failure as exc:
                    error = exc.code
            if error:
                media.state = "rejected"
                media.phase = "purge"
                media.failure_code = message.reason_code = error
                media.expires_at = now()
                media.save()
                remove(message, "rejected")
            else:
                media.state = media.phase = "ready"
                media.display_key, media.thumb_key = writes
                media.width, media.height = display[1]
                media.expires_at = message.expires_at
                media.save()
        keep = not error
        logging.getLogger(__name__).info("im.media legacy_render=%s", "published" if keep else "rejected")
    finally:
        if not keep:
            cleanup_objects(oss, writes)
    cleanup_objects(oss, [media.source_key])
