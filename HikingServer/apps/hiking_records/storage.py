from django.conf import settings

from common.exceptions import APIError
from common.oss_direct import bucket_for_upload
from common.oss_direct import sign_put as direct_sign_put
from common.oss_image import render_params

from .models import HikingUploadSession
from .serializers import PHOTO_EXTENSIONS

SIGNED_URL_SECONDS = 600


def sign_put(upload):
    _check_key(upload)
    return direct_sign_put(bucket_for_upload(upload.bucket), upload.final_key, SIGNED_URL_SECONDS,
                           upload.mime_type, md5=upload.content_md5, size=upload.size_bytes)


def original_key(activity_id, purpose, mime_type, file_id, client_file_uuid):
    root = f"hiking/{settings.HIKING_OSS_ENV}/private/activities/{activity_id}"
    if purpose == HikingUploadSession.Purpose.TRACK and mime_type == "application/gzip":
        return f"{root}/snapshots/{client_file_uuid}/track.json.gz"
    if purpose == HikingUploadSession.Purpose.PHOTO and mime_type in PHOTO_EXTENSIONS:
        return f"{root}/photos/{file_id}/original.{PHOTO_EXTENSIONS[mime_type]}"
    raise APIError("FILE_NOT_FOUND", status_code=404)


def _check_key(upload):
    expected = original_key(upload.activity.uuid, upload.purpose, upload.mime_type, upload.file_uuid,
                            upload.client_file_uuid)
    if upload.final_key != expected or upload.owner_id != upload.activity.owner_id:
        raise APIError("FILE_NOT_FOUND", status_code=404)


def sign_get(upload, *, preview_thumbnail=False, ttl=SIGNED_URL_SECONDS):
    options = {}
    if preview_thumbnail and (not isinstance(upload, HikingUploadSession)
                              or upload.purpose != HikingUploadSession.Purpose.PHOTO):
        raise APIError("FILE_NOT_FOUND", status_code=404)
    if isinstance(upload, HikingUploadSession):
        # Reconstruct the server-issued key. A corrupted record must never
        # sign a private file belonging to a different activity or environment.
        if not upload.file_id or upload.file.is_deleted or upload.activity.deleted_at:
            raise APIError("FILE_NOT_FOUND", status_code=404)
        if not (upload.owner_id == upload.file.user_id == upload.activity.owner_id):
            raise APIError("FILE_NOT_FOUND", status_code=404)
        _check_key(upload)
        if upload.file.object_key != upload.final_key:
            raise APIError("FILE_NOT_FOUND", status_code=404)
        options["params"] = {"response-cache-control": "private, no-store"}
        if preview_thumbnail:
            options["params"].update(render_params(450, 78))
    return bucket_for_upload(upload.bucket).sign_url(
        "GET", upload.final_key, ttl, slash_safe=True, **options,
    )
