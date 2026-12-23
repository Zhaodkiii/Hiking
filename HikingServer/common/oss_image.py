"""Only OSS handles image bytes. Never issue an unprocessed URL for a shared photo."""
import json
from dataclasses import dataclass

import oss2

from .exceptions import APIError


@dataclass(frozen=True)
class ImageInfo:
    width: int
    height: int
    version: str | None
    has_gps: bool = False


def inspect_image(bucket, key, *, size, mime, version=None):
    """Ask the storage image decoder for bounded metadata, never for the original body."""
    params = {"versionId": version} if version else {}
    try:
        result = bucket.get_object(key, process="image/info", params=params)
        try:
            if (result.content_type or "").split(";")[0] != "application/json":
                raise ValueError()
            raw = result.read(65537)
            if len(raw) > 65536:
                raise ValueError()
            data = json.loads(raw)
            if not isinstance(data, dict):
                raise ValueError()
            actual = data["Format"]["value"].lower()
            width, height = int(data["ImageWidth"]["value"]), int(data["ImageHeight"]["value"])
            if (min(width, height) < 1 or int(data["FileSize"]["value"]) != size or
                    actual not in {"image/jpeg": ("jpg", "jpeg"), "image/png": ("png",),
                                   "image/webp": ("webp",), "image/heic": ("heic", "heif")}.get(mime, ())
                    or int(data.get("FrameCount", {"value": "1"})["value"]) != 1):
                raise ValueError()
            return ImageInfo(width, height, result.headers.get("x-oss-version-id") or version,
                             any(k.lower().startswith("gps") for k in data))
        finally:
            result.close()
    except oss2.exceptions.OssError as exc:
        if exc.status == 404:
            raise APIError("OBJECT_NOT_UPLOADED", status_code=409) from None
        if exc.status in (400, 413, 415, 422):
            raise APIError("FILE_VERIFICATION_FAILED", status_code=422) from None
        raise APIError("OSS_UNAVAILABLE", status_code=503) from None
    except (TypeError, ValueError, AttributeError, KeyError, OverflowError, RecursionError):
        raise APIError("FILE_VERIFICATION_FAILED", status_code=422) from None


def render_params(variant_pixels, quality, *, version=None, upscale=False):
    """Only callers with fixed, server-selected variants may sign these parameters."""
    if not 1 <= quality <= 100 or (variant_pixels is not None and not 1 <= variant_pixels <= 16384):
        raise ValueError("Invalid image variant")
    resize = ""
    if variant_pixels:
        resize = f"resize,l_{variant_pixels}" + (",limit_0" if upscale else "") + "/"
    params = {"x-oss-process": f"image/auto-orient,1/{resize}quality,Q_{quality}/format,jpg"}
    if version:
        params["versionId"] = version
    return params
