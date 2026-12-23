import hashlib
import hmac
import zlib
from tempfile import SpooledTemporaryFile

import oss2
from django.conf import settings

from common.exceptions import APIError
from common.oss_direct import bucket_for_upload, worker_bucket
from common.oss_direct import sign_put as direct_sign_put
from common.oss_image import inspect_image, render_params

from .content import PHOTO_PIXEL_LIMIT, process_track
from .models import HikingUploadSession
from .serializers import PHOTO_EXTENSIONS

SIGNED_URL_SECONDS = 600
_CHUNK_SIZE = 256 * 1024


def read_original(upload):
    return read_verified(worker_bucket(upload.bucket), upload.final_key, upload.size_bytes, upload.sha256)


def read_verified(bucket, key, expected_size, expected_sha256):
    response = None
    try:
        response = bucket.get_object(key)
        contents = response.read(expected_size + 1)
    except oss2.exceptions.OssError as exc:
        raise APIError("OSS_UNAVAILABLE", status_code=503) from exc
    finally:
        if response is not None:
            response.close()
    if len(contents) != expected_size or not hmac.compare_digest(hashlib.sha256(contents).hexdigest(), expected_sha256):
        raise APIError("ROUTE_SOURCE_FILE_MISMATCH", status_code=422)
    return contents


def sign_put(upload):
    _check_key(upload)
    return direct_sign_put(bucket_for_upload(upload.bucket), upload.final_key, SIGNED_URL_SECONDS,
                           upload.mime_type, md5=upload.content_md5 or None, size=upload.size_bytes)


def original_key(activity_id, purpose, mime_type, file_id, client_file_uuid, generation=None):
    root = f"hiking/{settings.HIKING_OSS_ENV}/private/activities/{activity_id}"
    if generation:
        root += f"/retries/{generation}"
    if purpose == HikingUploadSession.Purpose.TRACK and mime_type == "application/gzip":
        return f"{root}/snapshots/{client_file_uuid}/track.json.gz"
    if purpose == HikingUploadSession.Purpose.PHOTO and mime_type in PHOTO_EXTENSIONS:
        return f"{root}/photos/{file_id}/original.{PHOTO_EXTENSIONS[mime_type]}"
    raise APIError("FILE_NOT_FOUND", status_code=404)


def _check_key(upload):
    expected = original_key(upload.activity.uuid, upload.purpose, upload.mime_type, upload.file_uuid,
                            upload.client_file_uuid, upload.generation)
    if upload.final_key != expected or upload.owner_id != upload.activity.owner_id:
        raise APIError("FILE_NOT_FOUND", status_code=404)


def sign_get(upload, *, preview_thumbnail=False):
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
        "GET", upload.final_key, SIGNED_URL_SECONDS, slash_safe=True, **options,
    )


def _verify_track(upload, response):
    digest = hashlib.sha256()
    size = 0
    with SpooledTemporaryFile(max_size=1024 * 1024) as stream:
        try:
            if (response.content_length != upload.size_bytes or response.content_type != upload.mime_type
                    or not response.etag):
                raise APIError("FILE_VERIFICATION_FAILED", status_code=422)
            while chunk := response.read(_CHUNK_SIZE):
                size += len(chunk)
                if size > upload.size_bytes:
                    raise APIError("FILE_VERIFICATION_FAILED", status_code=422)
                digest.update(chunk)
                stream.write(chunk)
        finally:
            response.close()
        if size != upload.size_bytes or digest.hexdigest() != upload.sha256:
            raise APIError("FILE_VERIFICATION_FAILED", status_code=422)
        stream.seek(0)
        try:
            return process_track(stream, upload.activity.uuid)
        except (OSError, EOFError, ValueError, AttributeError, TypeError, OverflowError,
                SyntaxError, RuntimeError, zlib.error):
            raise APIError("FILE_VERIFICATION_FAILED", status_code=422) from None


def already_exists(exc):
    return (isinstance(exc, oss2.exceptions.ObjectAlreadyExists)
            or (exc.status == 409 and exc.code in {"FileAlreadyExists", "ObjectAlreadyExists"}))


def verify_upload(upload):
    """Private write-once objects require no staging, HEAD, promotion or duplicate PUT."""
    _check_key(upload)
    bucket = worker_bucket(upload.bucket)
    if upload.purpose == HikingUploadSession.Purpose.PHOTO:
        # OSS enforces the signed length, Content-MD5, private ACL and no-overwrite.
        # SHA256 remains a client manifest until checked for public route rendering.
        info = inspect_image(bucket, upload.final_key, size=upload.size_bytes,
                             mime="image/heic" if upload.mime_type == "image/heif" else upload.mime_type)
        if info.width * info.height > PHOTO_PIXEL_LIMIT:
            raise APIError("FILE_VERIFICATION_FAILED", status_code=422)
        return {"width": info.width, "height": info.height}
    try:
        return _verify_track(upload, bucket.get_object(upload.final_key))
    except oss2.exceptions.NotFound:
        raise APIError("OBJECT_NOT_UPLOADED", status_code=409) from None
    except oss2.exceptions.OssError:
        raise APIError("OSS_UNAVAILABLE", status_code=503) from None
