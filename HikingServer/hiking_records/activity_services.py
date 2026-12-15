"""Activity revision and change-feed transactions."""

from datetime import datetime, timezone as datetime_timezone
import hashlib
import json
from uuid import UUID, uuid4

from django.core import signing
from django.core.serializers.json import DjangoJSONEncoder
from django.db import transaction
from django.db.models import OuterRef, Subquery
from django.utils import timezone

from common.exceptions import APIError
from .models import (
    HikingActivity,
    HikingActivityDraftItem,
    HikingActivityRevision,
    HikingIdempotencyReceipt,
    HikingRevisionFile,
    HikingSyncState,
    HikingUploadSession,
)


class _ActivityJSONEncoder(DjangoJSONEncoder):
    def default(self, value):
        if isinstance(value, datetime):
            # Keep the validated precision in both hashes and immutable snapshots.
            return value.astimezone(datetime_timezone.utc).isoformat().replace("+00:00", "Z")
        return super().default(value)


def _normalized(value):
    return json.loads(json.dumps(value, cls=_ActivityJSONEncoder, allow_nan=False))


def _digest(value):
    data = json.dumps(
        value, cls=_ActivityJSONEncoder, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False,
    )
    return hashlib.sha256(data.encode("utf-8")).hexdigest()


def _lock_owner(owner):
    # Every activity mutation locks the same account cursor first. Its increments
    # become visible in commit order and both revisions and receipts share that transaction.
    state, _ = HikingSyncState.objects.select_for_update().get_or_create(owner=owner)
    return state


def _activity(owner, activity_uuid, *, lock=False):
    query = HikingActivity.objects.select_for_update() if lock else HikingActivity.objects
    result = query.filter(owner=owner, uuid=activity_uuid).first()
    if result is None or result.deleted_at is not None:
        raise APIError("ACTIVITY_NOT_FOUND", status_code=404)
    return result


def _fetch_receipt(owner, operation, key, digest):
    if key is None:
        return None
    receipt = HikingIdempotencyReceipt.objects.filter(owner=owner, operation=operation, key_digest=_digest(key)).first()
    if receipt is None:
        return None
    if receipt.request_hash != digest:
        raise APIError("IDEMPOTENCY_CONFLICT", status_code=409)
    return receipt.response


def _receipt(owner, operation, key, digest, response):
    if key is not None:
        HikingIdempotencyReceipt.objects.create(
            owner=owner, operation=operation, key_digest=_digest(key), request_hash=digest, response=_normalized(response),
        )


def _assert_version(current, expected):
    if current != expected:
        raise APIError("REVISION_CONFLICT", status_code=409, details={"current_revision": current})


def _head(activity):
    return activity.revisions.filter(revision=activity.sync_revision).first()


def _revision_response(revision):
    return {
        "activity_id": str(revision.activity.uuid),
        "server_revision": revision.revision,
        "snapshot_id": str(revision.snapshot_uuid),
        "manifest_hash": revision.manifest_hash,
    }


@transaction.atomic
def put_activity(owner, A, payload, key=None):
    _lock_owner(owner)
    digest = _digest([str(A), payload])
    replay = _fetch_receipt(owner, "activity.put", key, digest)
    if replay is not None:
        return replay, False
    activity, _ = HikingActivity.objects.select_for_update().get_or_create(uuid=A, defaults={"owner": owner})
    if activity.owner_id != owner.pk or activity.deleted_at is not None:
        raise APIError("ACTIVITY_NOT_FOUND", status_code=404)

    # The file-only client may have created this shell before it supplies metadata.
    supplied = {"started_at": payload["started_at"], "activity_type": payload["activity_type"]}
    for name in ("reference_activity_uuid", "reference_version_id", "plan_uuid"):
        if name in payload:
            supplied[name] = payload[name]
    initialized = activity.started_at is not None
    if supplied.get("plan_uuid"):
        from hiking_plans.recording_context import valid_plan_context

        if initialized and activity.plan_uuid is None:
            supplied["plan_uuid"] = None
        elif not initialized and not valid_plan_context(
            owner, supplied["plan_uuid"], supplied.get("reference_version_id"), supplied["started_at"],
        ):
            # A phone may have started from a briefing cached before a change
            # or removal. Its private track can still be backed up independently.
            supplied["plan_uuid"] = None
    if initialized:
        if any(getattr(activity, name) != value for name, value in supplied.items()):
            raise APIError("ACTIVITY_IDENTITY_CONFLICT", status_code=409)
    else:
        for name, value in supplied.items():
            setattr(activity, name, value)
        activity.save(update_fields=[*supplied, "updated_at"])
    data = {"activity_id": str(activity.uuid), "server_revision": activity.sync_revision}
    _receipt(owner, "activity.put", key, digest, data)
    return data, not initialized


def _active_snapshot(activity, snapshot_id):
    if activity.revisions.filter(snapshot_uuid=snapshot_id).exists():
        raise APIError("SNAPSHOT_FINALIZED", status_code=409)


def _effective_items(activity, snapshot_id, kind, base):
    items = {item[f"{kind}_id"]: item.copy() for item in base.get(f"{kind}s", [])}
    drafts = activity.draft_items.filter(snapshot_uuid=snapshot_id, kind=kind)
    for draft in drafts:
        uid = str(draft.object_uuid)
        if draft.deleted:
            items.pop(uid, None)
        else:
            items[uid] = draft.body
    return items


def _validate_uploaded(activity, file_id, purpose):
    uploads = activity.uploads.filter(
        owner_id=activity.owner_id, file_uuid=file_id, purpose=purpose,
        file__is_deleted=False, file__user_id=activity.owner_id,
    )
    upload = uploads.first()
    if upload is None:
        raise APIError("FILE_NOT_READY", status_code=422)
    return upload


def _put_item(owner, A, object_id, payload, key, kind):
    _lock_owner(owner)
    operation = f"{kind}.put"
    digest = _digest([str(A), str(object_id), payload])
    replay = _fetch_receipt(owner, operation, key, digest)
    if replay is not None:
        return replay
    activity = _activity(owner, A, lock=True)
    snapshot_id = payload["snapshot_id"]
    _active_snapshot(activity, snapshot_id)
    head = _head(activity)
    base = head.manifest if head else {}
    existing = _effective_items(activity, snapshot_id, kind, base).get(str(object_id))
    previous_draft = activity.draft_items.filter(snapshot_uuid=snapshot_id, object_uuid=object_id, kind=kind).first()
    version = previous_draft.revision if previous_draft else (existing or {}).get("object_revision", 0)
    _assert_version(version, payload.get("object_revision", 0))
    if kind == "attachment":
        _validate_uploaded(activity, payload["file_id"], HikingUploadSession.Purpose.PHOTO)
    data = {f"{kind}_id": str(object_id), "snapshot_id": str(snapshot_id), "object_revision": version + 1}
    body = _normalized({**payload, **data})
    body.pop("snapshot_id", None)
    _write_draft(activity, snapshot_id, object_id, kind, body, version + 1)
    _receipt(owner, operation, key, digest, data)
    return data


def _write_draft(activity, snapshot_id, item_id, kind, body, revision, deleted=False):
    activity.draft_items.update_or_create(
        snapshot_uuid=snapshot_id, object_uuid=item_id, kind=kind,
        defaults={"body": body, "revision": revision, "deleted": deleted},
    )


@transaction.atomic
def put_waypoint(owner, A, object_id, payload, key):
    return _put_item(owner, A, object_id, payload, key, "waypoint")


@transaction.atomic
def put_attachment(owner, A, object_id, payload, key):
    return _put_item(owner, A, object_id, payload, key, "attachment")


def _delete_item(owner, A, object_id, snapshot_id, object_revision, key, kind, photos_action=None):
    _lock_owner(owner)
    operation = f"{kind}.delete"
    digest = _digest([str(A), str(object_id), str(snapshot_id), object_revision, photos_action])
    replay = _fetch_receipt(owner, operation, key, digest)
    if replay is not None:
        return
    activity = _activity(owner, A, lock=True)
    _active_snapshot(activity, snapshot_id)
    head = _head(activity)
    base = head.manifest if head else {}
    item = _effective_items(activity, snapshot_id, kind, base).get(str(object_id))
    if item is None:
        raise APIError("OBJECT_NOT_FOUND", status_code=404)
    _assert_version(item["object_revision"], object_revision)
    if kind == "waypoint":
        for attachment in _effective_items(activity, snapshot_id, "attachment", base).values():
            if attachment.get("waypoint_id") != str(object_id):
                continue
            if photos_action not in {"keep_in_album", "remove"}:
                raise APIError("PHOTOS_ACTION_REQUIRED", status_code=422)
            attachment = {
                **attachment, "role": "activity_photo", "waypoint_id": None,
                "object_revision": attachment["object_revision"] + 1,
            }
            _write_draft(
                activity, snapshot_id, UUID(attachment["attachment_id"]), "attachment", attachment,
                attachment["object_revision"], deleted=photos_action == "remove",
            )
    _write_draft(activity, snapshot_id, object_id, kind, item, object_revision + 1, deleted=True)
    _receipt(owner, operation, key, digest, {})


@transaction.atomic
def delete_waypoint(owner, A, object_id, snapshot_id, object_revision, key, photos_action=None):
    _delete_item(owner, A, object_id, snapshot_id, object_revision, key, "waypoint", photos_action)


@transaction.atomic
def delete_attachment(owner, A, object_id, snapshot_id, object_revision, key):
    _delete_item(owner, A, object_id, snapshot_id, object_revision, key, "attachment")


def _resolve_items(activity, payload, base, kind):
    items = _effective_items(activity, payload["snapshot_id"], kind, base)
    ids = [str(value) for value in payload.get(f"{kind}_ids", [])]
    if len(set(ids)) != len(ids):
        raise APIError("DUPLICATE_SNAPSHOT_OBJECT", status_code=422)
    if any(uid not in items for uid in ids):
        raise APIError("SNAPSHOT_OBJECT_NOT_FOUND", status_code=422)
    return [items[uid] for uid in ids]


def _validate_body(activity, payload):
    status = payload["status"]
    ended = payload.get("ended_at")
    if payload["started_at"] != activity.started_at:
        raise APIError("ACTIVITY_START_MISMATCH", status_code=422)
    if (status == "finished") != (ended is not None):
        raise APIError("INVALID_END_TIME", status_code=422)
    if ended is not None and ended < activity.started_at:
        raise APIError("INVALID_END_TIME", status_code=422)
    if activity.status == "finished" and (status != "finished" or ended != activity.ended_at):
        raise APIError("ACTIVITY_ALREADY_FINISHED", status_code=409)
    events = payload.get("events", [])
    if any(left["time"] > right["time"] for left, right in zip(events, events[1:])):
        raise APIError("INVALID_EVENT_ORDER", status_code=422)
    if payload.get("review") is not None and status != "finished":
        raise APIError("ACTIVITY_NOT_FINISHED", status_code=422)


def _validate_review(review, attachments):
    if review is None:
        if any(item["role"] == "review_photo" for item in attachments):
            raise APIError("REVIEW_REQUIRED", status_code=422)
        return
    photo_ids = [str(uid) for uid in review.get("photo_attachment_ids", [])]
    cover_id = review.get("cover_attachment_id")
    eligible = {item["attachment_id"] for item in attachments if item["role"] == "review_photo"}
    if len(set(photo_ids)) != len(photo_ids) or set(photo_ids) != eligible:
        raise APIError("INVALID_REVIEW_PHOTOS", status_code=422)
    if cover_id is not None and str(cover_id) not in eligible:
        raise APIError("INVALID_REVIEW_COVER", status_code=422)


def _collect_uploads(activity, payload, waypoints, attachments):
    track_id = payload.get("track_file_id")
    track = _validate_uploaded(activity, track_id, HikingUploadSession.Purpose.TRACK) if track_id else None
    points_by_id = {item["waypoint_id"]: item for item in waypoints}
    ids = {item["file_id"] for item in attachments}
    photos = {
        str(upload.file_uuid): upload for upload in activity.uploads.filter(
            owner_id=activity.owner_id, file_uuid__in=ids, purpose=HikingUploadSession.Purpose.PHOTO,
            file__is_deleted=False, file__user_id=activity.owner_id,
        )
    }
    if ids - photos.keys():
        raise APIError("FILE_NOT_READY", status_code=422)
    for item in attachments:
        waypoint_id = item.get("waypoint_id")
        if item["role"] == "waypoint_photo":
            if waypoint_id not in points_by_id:
                raise APIError("ATTACHMENT_WAYPOINT_MISMATCH", status_code=422)
        elif waypoint_id is not None:
            raise APIError("ATTACHMENT_WAYPOINT_MISMATCH", status_code=422)
        upload = photos[item["file_id"]]
        item.update(
            mime_type=upload.mime_type, size_bytes=upload.size_bytes, sha256=upload.sha256,
            processed_metadata=upload.processed_metadata,
        )

    if track is not None:
        meta = track.processed_metadata
    else:
        meta = {}
    if "track_endpoints" in payload:
        import math
        observed = meta.get("place_profile") or {}
        for point, key in zip(payload["track_endpoints"], ("start", "end")):
            if key not in observed or not all(math.isfinite(v) and abs(v - w) <= 1e-6
                                               for v, w in zip(point, observed[key])):
                raise APIError("TRACK_ENDPOINT_MISMATCH", status_code=422)
    segment_lengths = meta.get("segment_lengths_m", {})
    for item in waypoints:
        if item["geometry_kind"] == "track_segment":
            length = segment_lengths.get(item.get("segment_id"))
            if length is None or not 0 <= item["start_offset_m"] < item["end_offset_m"] <= length:
                raise APIError("INVALID_WAYPOINT_SEGMENT", status_code=422)
    return track, photos.values()


def _advance(state):
    state.change_cursor += 1
    state.save(update_fields=["change_cursor"])
    return state.change_cursor


@transaction.atomic
def commit_revision(owner, A, payload, key):
    state = _lock_owner(owner)
    digest = _digest([str(A), payload])
    replay = _fetch_receipt(owner, "activity.commit", key, digest)
    if replay is not None:
        return replay
    activity = _activity(owner, A, lock=True)
    if not activity.started_at:
        raise APIError("ACTIVITY_METADATA_REQUIRED", status_code=422)
    snapshot_id = payload["snapshot_id"]
    existing = activity.revisions.filter(snapshot_uuid=snapshot_id).first()
    if existing is not None:
        if existing.request_hash != digest:
            raise APIError("SNAPSHOT_CONFLICT", status_code=409)
        data = _revision_response(existing)
        _receipt(owner, "activity.commit", key, digest, data)
        return data

    _assert_version(activity.sync_revision, payload["base_revision"])
    _validate_body(activity, payload)
    if "destination_assignment" in payload:
        from hiking_routes.models import Destination
        chosen = payload.get("destination_id")
        if chosen is not None and not Destination.objects.filter(uuid=chosen, status="published").exists():
            raise APIError("DESTINATION_NOT_FOUND", status_code=404)
        activity.destination_id = chosen
        activity.destination_assignment = payload["destination_assignment"]
        activity.assignment_boundary_id = None
    head = _head(activity)
    base = head.manifest if head else {}
    waypoints = _resolve_items(activity, payload, base, "waypoint")
    attachments = _resolve_items(activity, payload, base, "attachment")
    _validate_review(payload.get("review"), attachments)
    track, photos = _collect_uploads(activity, payload, waypoints, attachments)
    if track and (not head or head.track_upload_id != track.pk) and track.processed_metadata.get(
            "place_profile") and "track_endpoints" not in payload:
        raise APIError("TRACK_ENDPOINTS_REQUIRED", status_code=422)
    manifest = _normalized({
        **payload, "activity_id": str(activity.uuid), "activity_type": activity.activity_type,
        "reference_activity_uuid": activity.reference_activity_uuid,
        "reference_version_id": activity.reference_version_id, "plan_uuid": activity.plan_uuid,
        "destination_id": activity.destination_id, "assignment_boundary_id": activity.assignment_boundary_id,
        "destination_assignment": activity.destination_assignment, "waypoints": waypoints, "attachments": attachments,
        "track_metadata": {k: v for k, v in track.processed_metadata.items() if k != "place_profile"} if track else None,
    })
    revision = HikingActivityRevision.objects.create(
        activity=activity, owner=owner, revision=activity.sync_revision + 1, base_revision=activity.sync_revision,
        snapshot_uuid=snapshot_id, change_cursor=_advance(state), kind="upsert", manifest=manifest,
        manifest_hash=_digest(manifest), request_hash=digest, track_upload=track,
    )
    file_uploads = [HikingRevisionFile(revision=revision, upload=upload) for upload in photos]
    if track is not None:
        file_uploads.append(HikingRevisionFile(revision=revision, upload=track))
    HikingRevisionFile.objects.bulk_create(file_uploads)
    activity.status = payload["status"]
    activity.ended_at = payload.get("ended_at")
    activity.sync_revision = revision.revision
    activity.save(update_fields=["status", "ended_at", "sync_revision", "updated_at",
                                 "destination_id", "destination_assignment", "assignment_boundary_id"])
    from hiking_routes.publication_jobs import invalidate_activity
    invalidate_activity(activity.pk)
    activity.draft_items.filter(snapshot_uuid=snapshot_id).delete()
    data = _revision_response(revision)
    _receipt(owner, "activity.commit", key, digest, data)
    return data


@transaction.atomic
def set_activity_destination(owner, A, payload, key):
    from hiking_routes.models import Destination

    state = _lock_owner(owner)
    digest = _digest([str(A), payload])
    replay = _fetch_receipt(owner, "activity.destination", key, digest)
    if replay is not None:
        return replay
    activity = _activity(owner, A, lock=True)
    _assert_version(activity.sync_revision, payload["base_revision"])
    head = _head(activity)
    if head is None or activity.status != "finished":
        raise APIError("ACTIVITY_NOT_FINISHED", status_code=409)

    destination_id = payload["destination_id"]
    if destination_id is not None and not Destination.objects.filter(
        uuid=destination_id, status=Destination.Status.PUBLISHED,
    ).exists():
        raise APIError("DESTINATION_NOT_FOUND", status_code=404)

    assignment = payload["assignment"]
    if activity.destination_id == destination_id and activity.destination_assignment == assignment:
        data = _revision_detail(head)
    else:
        snapshot_id = uuid4()
        manifest = _normalized({
            **head.manifest,
            "snapshot_id": snapshot_id,
            "base_revision": activity.sync_revision,
            "destination_id": destination_id,
            "assignment_boundary_id": None,
            "destination_assignment": assignment,
        })
        revision = HikingActivityRevision.objects.create(
            activity=activity, owner=owner, revision=activity.sync_revision + 1,
            base_revision=activity.sync_revision, snapshot_uuid=snapshot_id,
            change_cursor=_advance(state), kind="upsert", manifest=manifest,
            manifest_hash=_digest(manifest), request_hash=digest, track_upload=head.track_upload,
        )
        HikingRevisionFile.objects.bulk_create([
            HikingRevisionFile(revision=revision, upload_id=upload_id)
            for upload_id in head.revision_files.values_list("upload_id", flat=True)
        ])
        activity.destination_id = destination_id
        activity.assignment_boundary_id = None
        activity.destination_assignment = assignment
        activity.sync_revision = revision.revision
        activity.save(update_fields=[
            "destination_id", "assignment_boundary_id", "destination_assignment", "sync_revision", "updated_at",
        ])
        from hiking_routes.publication_jobs import invalidate_activity
        invalidate_activity(activity.pk)
        data = _revision_detail(revision)

    _receipt(owner, "activity.destination", key, digest, data)
    return data


def get_activity(owner, A):
    activity = _activity(owner, A)
    revision = _head(activity)
    if revision is None:
        raise APIError("ACTIVITY_NOT_FOUND", status_code=404)
    return _revision_detail(revision)


@transaction.atomic
def delete_activity(owner, A, base_revision, key):
    state = _lock_owner(owner)
    digest = _digest([str(A), base_revision])
    replay = _fetch_receipt(owner, "activity.delete", key, digest)
    if replay is not None:
        return replay
    activity = _activity(owner, A, lock=True)
    _assert_version(activity.sync_revision, base_revision)
    activity.deleted_at = timezone.now()
    activity.sync_revision += 1
    activity.save(update_fields=["deleted_at", "sync_revision", "updated_at"])
    data = _normalized({
        "activity_id": str(activity.uuid), "server_revision": activity.sync_revision, "deleted_at": activity.deleted_at,
    })
    HikingActivityRevision.objects.create(
        activity=activity, owner=owner, revision=activity.sync_revision, base_revision=base_revision,
        change_cursor=_advance(state), kind="delete", manifest=data, manifest_hash=_digest(data), request_hash=digest,
    )
    from hiking_routes.publication_jobs import invalidate_activity
    invalidate_activity(activity.pk, deleted=True)
    activity.draft_items.all().delete()
    _receipt(owner, "activity.delete", key, digest, data)
    return data


def _visible_revision(owner, A, **lookup):
    activity = _activity(owner, A)
    row = activity.revisions.filter(kind="upsert", **lookup).first()
    if row is None:
        raise APIError("REVISION_NOT_FOUND", status_code=404)
    return row


def get_revision_by_snapshot(owner, A, S):
    return _revision_response(_visible_revision(owner, A, snapshot_uuid=S))


def _revision_detail(revision):
    file_ids = revision.revision_files.order_by("upload__file_uuid").values_list("upload__file_uuid", flat=True)
    data = {**revision.manifest, **_revision_response(revision), "file_ids": [str(file_id) for file_id in file_ids]}
    if destination_id := data.get("destination_id"):
        from hiking_routes.models import Destination
        data["destination_name"] = Destination.objects.filter(
            uuid=destination_id, status="published").values_list("name", flat=True).first()
    return data


def get_revision(owner, A, revision):
    return _revision_detail(_visible_revision(owner, A, revision=revision))


def allowed_revision_file_ids(owner, A, revision):
    row = _visible_revision(owner, A, revision=revision)
    return set(row.revision_files.values_list("upload__file_uuid", flat=True))


def _watermark(owner):
    return HikingSyncState.objects.filter(owner=owner).values_list("change_cursor", flat=True).first() or 0


def _check_cursor(cursor, current):
    if not 0 <= cursor <= current:
        raise APIError("INVALID_SYNC_CURSOR", status_code=410)


_LIST_TOKEN_SALT = "hiking.activity-list"


def list_activities(owner, snapshot_cursor=None, page_token=None, limit=20):
    water = _watermark(owner)
    last_activity_id = 0
    if page_token:
        try:
            account, token_cursor, last_activity_id = signing.loads(page_token, salt=_LIST_TOKEN_SALT, max_age=3600)
            if account != str(owner.pk) or snapshot_cursor != token_cursor:
                raise signing.BadSignature
        except (ValueError, TypeError, signing.BadSignature):
            raise APIError("INVALID_PAGE_TOKEN", status_code=410) from None
    cursor = water if snapshot_cursor is None else snapshot_cursor
    _check_cursor(cursor, water)
    history = HikingActivityRevision.objects.filter(owner=owner, change_cursor__lte=cursor)
    last_revision = history.filter(activity=OuterRef("activity")).order_by("-change_cursor").values("pk")[:1]
    candidates = history.filter(
        activity_id__gt=last_activity_id, pk=Subquery(last_revision), kind="upsert",
    ).select_related("activity").order_by("activity_id")
    page = list(candidates[:limit + 1])
    items = [
        {
            "activity_id": str(row.activity.uuid), "server_revision": row.revision,
            **{name: row.manifest.get(name) for name in (
                "status", "activity_type", "started_at", "ended_at", "active_s", "elapsed_s", "distance_m",
            )},
        }
        for row in page[:limit]
    ]
    token = (
        signing.dumps([str(owner.pk), cursor, page[limit - 1].activity_id], salt=_LIST_TOKEN_SALT)
        if len(page) > limit else None
    )
    return {"items": items, "snapshot_cursor": cursor, "next_page_token": token}


def list_changes(owner, cursor=0, limit=20):
    _check_cursor(cursor, _watermark(owner))
    page = list(HikingActivityRevision.objects.filter(
        owner=owner, change_cursor__gt=cursor,
    ).select_related("activity").order_by("change_cursor")[:limit + 1])
    entries = page[:limit]
    return {
        "changes": [
            {
                "cursor": row.change_cursor, "activity_id": str(row.activity.uuid),
                "revision": row.revision, "kind": row.kind,
            }
            for row in entries
        ],
        "next_cursor": entries[-1].change_cursor if entries else cursor,
        "has_more": len(page) > limit,
    }
