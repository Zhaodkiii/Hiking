"""Private, write-once client grants and recovery for indeterminate PUTs.

Sign only against the public endpoint. The optional internal endpoint is
reserved for operational I/O such as deletion. Never log signed URLs.
"""
import os
import threading

import oss2
from django.conf import settings

from common.exceptions import APIError

_local = threading.local()


def _session():
    # A Celery child must not inherit an open connection from the parent.
    pid = os.getpid()
    if getattr(_local, "pid", None) != pid:
        _local.session = oss2.Session()
        _local.pid = pid
    return _local.session


class _WorkerBucket(oss2.Bucket):
    def sign_url(self, *args, **kwargs):
        raise APIError("OSS_CLIENT_ENDPOINT_REQUIRED", status_code=503)


def _bucket(name, *, internal=False):
    region = settings.ALIYUN_OSS_REGION
    public = settings.ALIYUN_OSS_ENDPOINT.rstrip("/")
    if (
        not name or name != settings.ALIYUN_OSS_BUCKET
        or not settings.ALIYUN_ACCESS_KEY_ID or not settings.ALIYUN_ACCESS_KEY_SECRET
        or not region or public != f"https://oss-{region}.aliyuncs.com"
        or region.endswith("-internal")
    ):
        raise APIError("OSS_CONFIGURATION_ERROR", status_code=503)
    endpoint = public
    if internal:
        override = (getattr(settings, "ALIYUN_OSS_INTERNAL_ENDPOINT", None)
                    or os.getenv("ALIYUN_OSS_INTERNAL_ENDPOINT") or "").strip().rstrip("/")
        if override and override != f"https://oss-{region}-internal.aliyuncs.com":
            raise APIError("OSS_CONFIGURATION_ERROR", status_code=503)
        endpoint = override or public
    auth = oss2.AuthV4(settings.ALIYUN_ACCESS_KEY_ID, settings.ALIYUN_ACCESS_KEY_SECRET)
    factory = _WorkerBucket if internal else oss2.Bucket
    return factory(auth, endpoint, name, region=region, session=_session(), connect_timeout=15)


def bucket_for_upload(bucket_name):
    """For signing both uploads and reads, never for internal endpoints."""
    return _bucket(bucket_name)


def worker_bucket(bucket_name=None):
    """For server-side object I/O. Do not sign client URLs with this bucket."""
    return _bucket(settings.ALIYUN_OSS_BUCKET if bucket_name is None else bucket_name, internal=True)


def sign_put(bucket, key, ttl, mime, *, md5=None, size=None):
    """Use a fresh, server-generated key. Always sign privacy and write-once headers."""
    if not key or not mime or not 0 < ttl <= 3600:
        raise ValueError("Invalid upload grant")
    headers = {"Content-Type": mime, "x-oss-object-acl": "private", "x-oss-forbid-overwrite": "true"}
    if md5:
        headers["Content-MD5"] = md5
    options = {}
    if size is not None:
        if type(size) is not int or size <= 0:
            raise ValueError("Invalid upload size")
        headers["Content-Length"] = str(size)
        options["additional_headers"] = ["content-length"]
    url = bucket.sign_url("PUT", key, ttl, headers=headers, slash_safe=True, **options)
    return url, headers


def _check_metadata(result, size, mime):
    if result.content_length != size or result.content_type != mime or not result.etag:
        raise APIError("FILE_VERIFICATION_FAILED", status_code=422)


def checked_head(bucket, key, *, size, mime):
    """Recovery path for an uncertain PUT outcome. None means the key is absent."""
    try:
        head = bucket.head_object(key)
    except oss2.exceptions.OssError as exc:
        if exc.status == 404:
            return None
        raise APIError("OSS_UNAVAILABLE", status_code=503) from None
    _check_metadata(head, size, mime)
    return head
