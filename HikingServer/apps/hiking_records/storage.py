import hashlib
import hmac
import zlib
from tempfile import SpooledTemporaryFile
from urllib.parse import urlsplit

import oss2
from django.conf import settings
from PIL import Image

from common.exceptions import APIError
from common.oss_acl import require_private_reuse

from .content import process_photo, process_track
from .models import HikingUploadSession
from .serializers import PHOTO_EXTENSIONS

SIGNED_URL_SECONDS = 600
_CHUNK_SIZE = 256 * 1024


def bucket_for_upload(bucket_name):
    if bucket_name != settings.ALIYUN_OSS_BUCKET:
        raise APIError("OSS_CONFIGURATION_ERROR", status_code=503)
    endpoint = settings.ALIYUN_OSS_ENDPOINT
    endpoint_url = urlsplit(endpoint)
    if (
        endpoint_url.scheme != "https" or not endpoint_url.hostname
        or not settings.ALIYUN_ACCESS_KEY_ID or not settings.ALIYUN_ACCESS_KEY_SECRET
    ):
        raise APIError("OSS_CONFIGURATION_ERROR", status_code=503)
    signer = oss2.AuthV4(settings.ALIYUN_ACCESS_KEY_ID, settings.ALIYUN_ACCESS_KEY_SECRET)
    return oss2.Bucket(signer, endpoint, bucket_name, region=settings.ALIYUN_OSS_REGION, connect_timeout=15)


def read_original(upload):
    return read_verified(bucket_for_upload(upload.bucket), upload.final_key, upload.size_bytes, upload.sha256)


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
    headers = {"Content-Type": upload.mime_type, "x-oss-object-acl": "private"}
    url = bucket_for_upload(upload.bucket).sign_url(
        "PUT", upload.staging_key, SIGNED_URL_SECONDS, headers=headers, slash_safe=True,
    )
    return url, headers


def original_key(activity_id, purpose, mime_type, file_id, client_file_uuid):
    root = f"hiking/{settings.HIKING_OSS_ENV}/private/activities/{activity_id}"
    if purpose == HikingUploadSession.Purpose.TRACK and mime_type == "application/gzip":
        return f"{root}/snapshots/{client_file_uuid}/track.json.gz"
    if purpose == HikingUploadSession.Purpose.PHOTO and mime_type in PHOTO_EXTENSIONS:
        return f"{root}/photos/{file_id}/original.{PHOTO_EXTENSIONS[mime_type]}"
    raise APIError("FILE_NOT_FOUND", status_code=404)


def sign_get(upload):
    options = {}
    if isinstance(upload, HikingUploadSession):
        # Reconstruct the server-issued key. A corrupted record must never
        # sign a private file belonging to a different activity or environment.
        if not upload.file_id or upload.file.is_deleted or upload.activity.deleted_at:
            raise APIError("FILE_NOT_FOUND", status_code=404)
        if not (upload.owner_id == upload.file.user_id == upload.activity.owner_id):
            raise APIError("FILE_NOT_FOUND", status_code=404)
        expected = original_key(upload.activity.uuid, upload.purpose, upload.mime_type,
                                upload.file_uuid, upload.client_file_uuid)
        if upload.final_key != expected or upload.file.object_key != expected:
            raise APIError("FILE_NOT_FOUND", status_code=404)
        # Also cover older objects created before Cache-Control was set at copy.
        options["params"] = {"response-cache-control": "private, no-store"}
    return bucket_for_upload(upload.bucket).sign_url(
        "GET", upload.final_key, SIGNED_URL_SECONDS, slash_safe=True, **options,
    )


def _verify_object(bucket, key, upload, head):
    if head.content_length != upload.size_bytes or head.content_type != upload.mime_type or not head.etag:
        raise APIError("FILE_VERIFICATION_FAILED", status_code=422)
    digest = hashlib.sha256()
    size = 0
    response = bucket.get_object(key, headers={"If-Match": head.etag})
    with SpooledTemporaryFile(max_size=1024 * 1024) as stream:
        try:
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
            if upload.purpose == HikingUploadSession.Purpose.TRACK:
                return process_track(stream, upload.activity.uuid)
            return process_photo(stream, upload.mime_type)
        except (OSError, EOFError, ValueError, AttributeError, TypeError, OverflowError,
                SyntaxError, RuntimeError, zlib.error, Image.DecompressionBombError):
            raise APIError("FILE_VERIFICATION_FAILED", status_code=422) from None


def already_exists(exc):
    return (isinstance(exc, oss2.exceptions.ObjectAlreadyExists)
            or (exc.status == 409 and exc.code in {"FileAlreadyExists", "ObjectAlreadyExists"}))


def verify_and_promote(upload):
    """Copy checked bytes into the server-owned key, recovering interrupted confirms."""
    bucket = bucket_for_upload(upload.bucket)
    try:
        try:
            existing = bucket.head_object(upload.final_key)
        except oss2.exceptions.NotFound:
            existing = None
        if existing is not None:
            require_private_reuse(bucket, upload.final_key, head=existing)
            return _verify_object(bucket, upload.final_key, upload, existing)
        try:
            staged = bucket.head_object(upload.staging_key)
        except oss2.exceptions.NotFound:
            raise APIError("OBJECT_NOT_UPLOADED", status_code=409) from None
        metadata = _verify_object(bucket, upload.staging_key, upload, staged)
        try:
            bucket.copy_object(
                upload.bucket,
                upload.staging_key,
                upload.final_key,
                headers={
                    "x-oss-copy-source-if-match": staged.etag,
                    "x-oss-forbid-overwrite": "true",
                    "x-oss-object-acl": "private",
                    "x-oss-metadata-directive": "REPLACE",
                    "Content-Type": upload.mime_type,
                    "Cache-Control": "private, no-store",
                },
            )
        except oss2.exceptions.OssError as exc:
            if not already_exists(exc):
                raise
        else:
            # A successful server-side conditional copy promoted the exact bytes whose
            # SHA-256 and decoded format were just checked. A collision still needs a GET.
            return metadata
        final = bucket.head_object(upload.final_key)
        require_private_reuse(bucket, upload.final_key, head=final)
        return _verify_object(bucket, upload.final_key, upload, final)
    except oss2.exceptions.PreconditionFailed:
        raise APIError("UPLOADED_OBJECT_CHANGED", status_code=409) from None
    except oss2.exceptions.OssError:
        raise APIError("OSS_UNAVAILABLE", status_code=503) from None


def remove_staging(upload):
    try:
        bucket_for_upload(upload.bucket).delete_object(upload.staging_key)
    except (oss2.exceptions.OssError, APIError):
        # A transient cleanup error must not hide a committed file from the client.
        return
