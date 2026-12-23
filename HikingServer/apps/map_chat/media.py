"""Single-object OSS authorizations. No generic file-owner access to staging or derivatives."""

import logging
from collections import defaultdict
from datetime import timedelta
from uuid import uuid4

import oss2
from django.conf import settings
from django.db import transaction
from django.utils.timezone import now
from common.oss_direct import bucket_for_upload, sign_put, worker_bucket
from common.exceptions import APIError
from common.oss_image import inspect_image, render_params

from .photo_timing import mark as photo_mark
from .core import Failure, fail, get_room, visible_messages
from .models import Media
from .relationships import check_capacity, unrestricted


def bucket(*, worker=False):
    return worker_bucket() if worker else bucket_for_upload(settings.ALIYUN_OSS_BUCKET)


def source_key():
    return f"hiking/im/master/{uuid4().hex}.jpg"


def allow_new_image(request, room):
    if not settings.IM_IMAGES or not room.image_enabled or not settings.IM_TEXT_ENABLED:
        fail("IMAGE_DISABLED", 403)


def response(media, issue=False, signer=None):
    expired = (
        media.message_id is None
        and media.state in ("allocated", "uploaded", "processing", "ready")
        and media.expires_at <= now()
    )
    data = dict(
        media_id=str(media.uuid),
        generation=media.generation,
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
        url, headers = sign_put(signer or bucket(), media.source_key, ttl, media.mime, md5=media.upload_md5, size=media.byte_count)
        data["upload"] = dict(
            method="PUT",
            url=url,
            headers=headers,
            expires_at=now() + timedelta(seconds=ttl),
            max_bytes=media.byte_count,
        )
    return data


def _authorized(user, rows, *, reveal=False):
    """One room check and one message visibility set per room, never shared across requests."""
    from .rooms import read_window

    groups = defaultdict(list)
    for item in rows:
        if item.room_id == item.message.room_id:
            groups[item.room.uuid].append(item)
    for room_id, items in groups.items():
        try:
            room = get_room(user, room_id)
        except Failure:
            continue
        visible = set(visible_messages(room, user).filter(
            pk__in=[item.message_id for item in items]
        ).values_list("pk", flat=True))
        folded = not reveal and room.pair_id and not unrestricted(room.pair)
        _, room_end = read_window(room, now())
        for item in items:
            if item.message_id in visible and not (folded and item.owner_id != user.pk):
                yield item, min(room_end, item.expires_at, item.message.expires_at)


def _links(user, ids, variant, *, reveal=False):
    ready = Media.objects.filter(
        state="ready", message__isnull=False, expires_at__gt=now()
    ).select_related("room", "message", "owner").only(
        "uuid", "generation", "ordinal", "object_version", "source_key", "quality", "expires_at",
        "room__uuid", "owner__is_active", "message__room_id", "message__uuid",
        "message__extension", "message__expires_at",
    )
    rows = _authorized(user, ready.filter(uuid__in=ids), reveal=reveal)
    allowed = {}
    forwarded = defaultdict(lambda: defaultdict(list))
    for item, deadline in rows:
        source = (item.message.extension or {}).get("forward_source")
        if source:
            forwarded[item.owner][(str(source), item.ordinal)].append((item, deadline))
        else:
            allowed[str(item.uuid)] = (item, deadline, item.generation)
    # Forwarded IDs have their own revision and must satisfy both message leases.
    for owner, refs in forwarded.items():
        originals = ready.filter(owner=owner, message__uuid__in={key[0] for key in refs})
        for original, end in _authorized(owner, originals):
            for item, deadline in refs.get((str(original.message.uuid), original.ordinal), ()):
                allowed[str(item.uuid)] = (original, min(deadline, end), item.generation)

    results = []
    signer = None
    for mid in ids:
        result = {"media_id": str(mid), "variant": variant, "available": False}
        results.append(result)
        entry = allowed.get(str(mid).lower())
        if not entry:
            continue
        media, deadline, revision = entry
        key = media.source_key
        if (not key.startswith("hiking/im/master/") or variant not in ("thumb", "display", "high")
                or (variant == "high" and media.quality != "high")):
            continue
        stamp = now()
        ttl = min(60, int((deadline - stamp).total_seconds()))
        if ttl < 1:
            continue
        if signer is None:
            signer = bucket()
        # Keep the stored object's no-store default. Only this authorized GET may
        # override it. Explicit reveals never persist.
        read_until = min(deadline, stamp + timedelta(minutes=5))
        control = "private, no-store" if reveal else f"private, max-age={ttl}, must-revalidate"
        # The private master is never served raw, even for high resolution.
        # The signed GET binds the exact transformation and object version.
        spec = {"thumb": (320, 82), "display": (2048, 85), "high": (None, 95)}
        params = render_params(*spec[variant], version=media.object_version)
        params["response-cache-control"] = control
        result.update(
            available=True,
            resource_rev=revision,
            read_valid_until=read_until,
            url=signer.sign_url("GET", key, ttl, params=params, slash_safe=True),
            expires_at=stamp + timedelta(seconds=ttl),
        )
        photo_mark("read_grant", mid)
    return results


def link(user, media_id, variant, *, reveal=False):
    return _links(user, [media_id], variant, reveal=reveal)[0]


def allocate(user, room, parts):
    """Share the room lock, quota snapshot, signer and INSERT across a whole album."""
    from django.contrib.auth import get_user_model
    from django.db.models import Count, Q

    ids = [part["client_media_id"].lower() for part in parts]
    if len(set(ids)) != len(ids):
        fail("INVALID_ARGUMENT")
    get_user_model().objects.select_for_update().only("pk").get(pk=user.pk)
    existing = {str(m.client_media_id): m for m in Media.objects.filter(owner=user, client_media_id__in=ids)}
    grants, new = [], []
    expires = now() + timedelta(minutes=15)
    for cid, part in zip(ids, parts):
        if part["mime"] not in ("image/jpeg", "image/png"):
            fail("UNSUPPORTED_MEDIA_TYPE", 415)
        attrs = dict(room_id=room.pk, mime=part["mime"], byte_count=part["bytes"],
                     sha256=part["sha256"], upload_md5=part["content_md5"], source=part["source"],
                     quality=part["quality"], width=part["width"], height=part["height"])
        item = existing.get(cid)
        if item:
            if any(getattr(item, key) != value for key, value in attrs.items()):
                fail("CLIENT_ID_CONFLICT", 409)
        else:
            item = Media(owner=user, client_media_id=cid, source_key=source_key(),
                         state="allocated", phase="awaiting_upload", expires_at=expires, **attrs)
            new.append(item)
        grants.append(item)
    if new:
        if room.pair_id:
            check_capacity(room.pair, user)
        usage = Media.objects.filter(
            owner=user, message=None, expires_at__gt=now(),
            state__in=["allocated", "uploaded", "processing", "ready"],
        ).aggregate(active=Count("pk", filter=~Q(state="ready")), total=Count("pk"))
        if usage["active"] + len(new) > 9 or usage["total"] + len(new) > 18:
            fail("TOO_MANY_UPLOADS", 429, retry_after=5)
        Media.objects.bulk_create(new)
        for item in new:
            photo_mark("grant", item.uuid, n=item.byte_count)
    signer = bucket()
    return [response(item, True, signer) for item in grants]


def handle(op, request, body, **kwargs):
    user = request.user
    if op == "getLink":
        return link(user, kwargs["media_id"], body["variant"], reveal=body.get("reveal", False))
    if op == "batchLinks":
        return {"items": _links(user, body["media_ids"], "thumb")}
    if op in ("allocateMedia", "allocateBatch"):
        parts = body["items"] if op == "allocateBatch" else [body]
        room = get_room(user, kwargs["room_id"], write=True, lock=True)
        allow_new_image(request, room)
        grants = allocate(user, room, parts)
        return {"items": grants} if op == "allocateBatch" else grants[0]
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
    room = get_room(user, media.room.uuid, write=op == "renewMedia")
    if op == "mediaStatus":
        return response(media)
    if not media.message_id:
        allow_new_image(request, room)
        if room.pair_id:
            check_capacity(room.pair, user)
    elif not room.image_enabled or not settings.IM_IMAGES:
        fail("IMAGE_DISABLED", 403)
    if media.expires_at <= now() and media.state in ("allocated", "uploaded", "expired"):
        fail("MEDIA_EXPIRED", 410)
    if media.state != "allocated":
        return response(media)
    generation = media.generation
    try:
        photo_mark("head_begin", media.uuid)
        head = bucket().head_object(media.source_key)
        photo_mark("head_done", media.uuid, n=head.content_length if head else 0)
    except oss2.exceptions.NotFound:
        head = None
    media = Media.objects.select_for_update().get(pk=media.pk)
    if media.generation != generation:
        fail("STALE_GENERATION", 409)
    if media.state != "allocated":
        return response(media)
    if media.expires_at <= now():
        fail("MEDIA_EXPIRED", 410)
    if head is None:
        if not request.im_replay:
            media.source_key = source_key()
            media.generation += 1
            media.save()
        return response(media, True)
    if head.content_length != media.byte_count or head.content_type != media.mime or not head.etag:
        fail("FILE_VERIFICATION_FAILED", 422)
    media.object_version = head.headers.get("x-oss-version-id")
    media.state = "uploaded"
    media.phase = "uploaded"
    media.save()
    photo_mark("uploaded", media.uuid)
    enqueue(media)
    return response(media)


def enqueue(media):
    from .tasks import process_media

    transaction.on_commit(lambda: process_media.delay(media.pk, media.generation), robust=True)


def verify(item, oss):
    photo_mark("info_begin", item.uuid)
    try:
        info = inspect_image(oss, item.source_key, size=item.byte_count, mime=item.mime,
                             version=item.object_version)
    except APIError as exc:
        if exc.status_code >= 500:
            raise
        fail(exc.msg, exc.status_code)
    if (info.width, info.height) != (item.width, item.height) or info.has_gps:
        fail("INVALID_IMAGE", 422)
    item.object_version = info.version
    photo_mark("info_done", item.uuid)


def process(pk, generation):
    """One small metadata request. Neither the web process nor the worker reads pixels."""
    with transaction.atomic():
        item = Media.objects.select_for_update().filter(pk=pk, generation=generation, state="uploaded").first()
        if not item or item.expires_at <= now():
            return
        item.state = "processing"
        item.save()
    photo_mark("processing", item.uuid, n=generation)
    error = None
    try:
        verify(item, bucket(worker=True))
    except Failure as exc:
        error = exc.code
    except oss2.exceptions.NoSuchKey:
        error = "OBJECT_NOT_UPLOADED"
    except Exception:
        # Only the owner of this lease may release it. Beat repairs a crashed worker.
        photo_mark("deferred", item.uuid)
        logging.getLogger(__name__).warning("IM master validation deferred")
        Media.objects.filter(pk=pk, generation=generation, state="processing").update(
            state="uploaded", updated_at=now())
        return False
    with transaction.atomic():
        media = Media.objects.select_for_update().filter(pk=pk, generation=generation, state="processing").first()
        if not media:
            return
        if media.expires_at <= now() or not media.owner.is_active or not media.room.image_enabled or not settings.IM_IMAGES:
            error = "MEDIA_UNAVAILABLE"
        if error:
            media.state, media.phase = "rejected", "purge"
            media.failure_code = error
            media.expires_at = now()
        else:
            media.state = media.phase = "ready"
            media.object_version = item.object_version
        media.save()
    photo_mark("failed" if error else "ready", media.uuid)
    if media.message_id:
        finish_intent(media.message_id)
    return True


def finish_intent(message_id):
    """Serialize with room sends, cancellation and membership changes. Never hold locks over OSS."""
    from .models import Message, Pair, Room
    from .messages import publish, remove
    from .journal import collect

    pending = Message.objects.filter(pk=message_id, state="pending")
    parent = pending.values("room_id", "room__pair_id").first()
    if not parent:
        return
    with transaction.atomic(), collect():
        if parent["room__pair_id"]:
            Pair.objects.select_for_update().get(pk=parent["room__pair_id"])
        room = Room.objects.select_for_update().get(pk=parent["room_id"])
        message = pending.select_for_update().first()
        if not message:
            return
        message.room = room
        items = list(Media.objects.select_for_update().filter(message=message).order_by("ordinal"))
        if not items:
            return
        reason = next((m.failure_code or "MEDIA_UNAVAILABLE" for m in items
                       if m.state in ("cancelled", "rejected", "expired") or m.expires_at <= now()), None)
        if not reason and any(m.state != "ready" for m in items):
            return
        if not reason:
            try:
                with transaction.atomic():
                    if not (settings.IM_IMAGES and settings.IM_ENABLED and settings.IM_TEXT_ENABLED
                            and room.image_enabled and message.author_id and message.author.user.is_active):
                        fail("MEDIA_UNAVAILABLE", 403)
                    if room.pair_id and len(items) > 1:
                        from .relationships import unrestricted
                        if not unrestricted(room.pair):
                            fail("STRANGER_LIMIT_REACHED", 403)
                    publish(message)
                    Media.objects.filter(message=message).update(expires_at=message.expires_at)
            except Failure as exc:
                reason = exc.code
                message.refresh_from_db()
        if reason:
            message.reason_code = reason
            remove(message, "rejected")
        else:
            photo_mark("published", message.client_message_id, link=message.uuid)
