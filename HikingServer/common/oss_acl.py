"""Fail closed when reusing an OSS key whose ACL we did not set in this write."""
import oss2

from common.exceptions import APIError


def require_private_reuse(bucket, key, *, head=None):
    # Never inherit bucket defaults or "fix" a historical key here. It can
    # belong to another active version, and changing its ACL is an audited job.
    try:
        result = bucket.get_object_acl(key)
    except (oss2.exceptions.OssError, OSError, ValueError, AttributeError):
        raise APIError("OSS_ACL_UNAVAILABLE", status_code=503) from None
    acl = getattr(result, "acl", None)
    if acl != oss2.OBJECT_ACL_PRIVATE:
        if acl in ("default", "public-read", "public-read-write"):
            raise APIError("OSS_OBJECT_NOT_PRIVATE", status_code=409)
        raise APIError("OSS_ACL_UNAVAILABLE", status_code=503)
    version = getattr(head, "versionid", None)
    if version and version != "null" and getattr(result, "versionid", None) != version:
        raise APIError("UPLOADED_OBJECT_CHANGED", status_code=409)
