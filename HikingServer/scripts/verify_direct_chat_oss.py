"""Run .venv/bin/python -m scripts.verify_direct_chat_oss to exercise real OSS.

Two isolated destination users. The test sends one high-quality photo, then
two ordered photos. The Celery handler is invoked synchronously in the local
transaction, with real OSS image/info and signed transformations.
"""
import base64
from concurrent.futures import ThreadPoolExecutor
from hashlib import md5, sha256
from io import BytesIO
import json
from pathlib import Path
import re
from tempfile import NamedTemporaryFile
from time import perf_counter, sleep
import traceback
from unittest.mock import patch
from urllib.parse import urlsplit

from PIL import Image
import requests

from scripts.hk31_oss_qa import isolated_oss


def elapsed(start):
    return round((perf_counter() - start) * 1000, 1)


def fixture(width, height):
    photo = Image.effect_noise((width, height), 40).convert("RGB")
    exif = Image.Exif()
    exif[0x010E] = "hk31-chat-description"
    out = BytesIO()
    photo.save(out, "JPEG", quality=84, exif=exif)
    return out.getvalue()


def put(slot):
    grant, data = slot
    upload = grant["upload"]
    t = perf_counter()
    reply = requests.put(upload["url"], data=data, headers=upload["headers"],
                         timeout=30, allow_redirects=False)
    if reply.status_code != 200:
        print("OSS_PUT_STATUS", reply.status_code, flush=True)
        raise RuntimeError("PUT failed")
    return elapsed(t)


def run_case(case, sizes, keys, log):
    from django.conf import settings
    from common.oss_direct import worker_bucket
    from map_chat import media
    from map_chat.models import Media, Message
    from map_chat.test_chat import public, uid

    case.login(case.a)
    files = [fixture(*dims) for dims in sizes]
    inputs = [dict(client_media_id=uid(), mime="image/jpeg", quality="high", source="album",
                   width=w, height=h, bytes=len(data), sha256=sha256(data).hexdigest(),
                   content_md5=base64.b64encode(md5(data).digest()).decode())
              for (w, h), data in zip(sizes, files, strict=True)]
    start = perf_counter()
    grants = case.call(case.r + "media-batch/", {"items": inputs})["items"]
    auth_ms = elapsed(start)
    mids = [g["media_id"] for g in grants]
    rows = [Media.objects.get(owner=case.a, uuid=mid) for mid in mids]
    for item, grant, part in zip(rows, grants, inputs, strict=True):
        obj = item.source_key
        url = urlsplit(grant["upload"]["url"])
        host = f"{settings.ALIYUN_OSS_BUCKET}.oss-{settings.ALIYUN_OSS_REGION}.aliyuncs.com"
        if (not re.fullmatch(r"hiking/im/master/[0-9a-f]{32}\.jpg", obj)
                or url.scheme != "https" or url.netloc != host or url.path != "/" + obj):
            raise RuntimeError("Unexpected upload destination")
        hdr = grant["upload"]["headers"]
        assert hdr["Content-MD5"] == part["content_md5"] and hdr["Content-Length"] == str(part["bytes"])
        assert hdr["x-oss-forbid-overwrite"] == "true" and hdr["x-oss-object-acl"] == "private"
        keys.add(obj)
        print(json.dumps(obj), file=log, flush=True)
    t = perf_counter()
    with ThreadPoolExecutor(max_workers=2) as pool:
        upload_times = list(pool.map(put, zip(grants, files, strict=True)))
    wall_ms = elapsed(t)
    packet = public()
    del packet["body"]
    packet.update(kind="album" if len(rows) > 1 else "image", media_ids=mids,
                  upload_generations=[g["generation"] for g in grants])
    if len(rows) > 1:
        packet["presentation"] = "stack"
    t = perf_counter()
    pending = case.call(case.msg, packet, status=202)
    assert pending["state"] == "pending"
    intent_ms = elapsed(t)
    through_intent = elapsed(start)
    storage = worker_bucket()
    get = storage.get_object
    metadata = []

    def info_only(key, **kwargs):
        if kwargs.get("process") != "image/info":
            raise AssertionError("Worker attempted to read master bytes")
        result = get(key, **kwargs)
        metadata.append(result.content_length)
        return result

    t = perf_counter()
    with patch.object(media, "worker_bucket", return_value=storage), \
            patch.object(storage, "get_object", info_only), \
            patch.object(storage, "head_object", side_effect=AssertionError("Redundant HEAD")), \
            patch.object(storage, "put_object", side_effect=AssertionError("Redundant PUT")):
        # Complete in reverse order to catch changes to the message's album order.
        for i, item in enumerate(reversed(rows)):
            for attempt in range(3):
                if media.process(item.pk, item.generation):
                    break
                print("OSS_WORKER_RETRY", attempt + 1, flush=True)
                sleep(1)
            item.refresh_from_db()
            assert item.state == "ready"
            if i < len(rows) - 1:
                assert Message.objects.get(uuid=pending["message_id"]).state == "pending"
    worker_ms = elapsed(t)
    through_publish = elapsed(start)
    assert len(metadata) == len(rows)
    published = case.call(case.msg, packet)
    assert published["state"] == "published" and published["message_id"] == pending["message_id"]
    assert [a["media_id"] for a in published["message"]["attachments"]] == mids
    print("CHAT_OSS", dict(count=len(files), sizes=list(map(len, files)), auth_ms=auth_ms,
                           put_ms=upload_times, upload_wall_ms=wall_ms, submit_ms=intent_ms,
                           through_intent_ms=through_intent, worker_ms=worker_ms,
                           through_publish_ms=through_publish, metadata_bytes=metadata), flush=True)
    case.login(case.b)
    received = next(m for m in case.call(case.msg)["items"] if m["id"] == pending["message_id"])
    assert [a["media_id"] for a in received["attachments"]] == mids
    assert all("sender_preview" not in a for a in received["attachments"])
    with requests.Session() as client:
        for row, dims, grant in zip(rows, sizes, grants, strict=True):
            assert storage.get_object_acl(row.source_key).acl == "private"
            # Check only the generated object owned by this isolated test.
            bare = grant["upload"]["url"].partition("?")[0]
            with client.get(bare, timeout=15, stream=True, allow_redirects=False) as anonymous:
                print("CHAT_ANONYMOUS", anonymous.status_code, flush=True)
                assert anonymous.status_code == 403
            for variant in ("thumb", "display", "high"):
                t = perf_counter()
                resource = case.call(f"media/{row.uuid}/access/", {"variant": variant})
                url = urlsplit(resource["url"])
                assert resource["available"] and url.hostname == host and "x-oss-process" in url.query
                result = client.get(resource["url"], timeout=25, allow_redirects=False)
                assert result.status_code == 200
                assert "private" in result.headers["Cache-Control"] and "no-store" not in result.headers["Cache-Control"]
                with Image.open(BytesIO(result.content), formats=["JPEG"]) as decoded:
                    decoded.load()
                    if variant == "thumb":
                        assert max(decoded.size) == 320
                    else:
                        assert decoded.size == dims
                    assert not decoded.getexif() and b"hk31-chat-description" not in result.content
                    print("CHAT_GET", variant, decoded.size, len(result.content), "ms", elapsed(t),
                          "exif_stripped", True, flush=True)


def run():
    with isolated_oss():
        from django.test import TestCase
        from map_chat.test_chat import Base
        from common.oss_direct import worker_bucket

        class Case(Base, TestCase):
            pass

        case = Case()
        case.setUp()
        case.api.credentials(HTTP_X_IM_MEDIA_PROTOCOL="2")
        case.call(case.msg)  # exclude Django URL import from the stopwatch
        keys = set()
        with NamedTemporaryFile(mode="w", prefix="hk31-chat-", suffix=".jsonl", delete=False) as log:
            try:
                run_case(case, [(960, 1000)], keys, log)
                run_case(case, [(640, 768), (768, 640)], keys, log)
            finally:
                count = len(keys)
                for attempt in range(5):
                    if not keys:
                        break
                    if attempt:
                        sleep(2 ** (attempt - 1))
                    for key in list(keys):
                        try:
                            if worker_bucket().delete_object(key).status == 204:
                                keys.remove(key)
                        except Exception:
                            continue
                print("CHAT_CLEANUP", count, "errors", len(keys))
                if keys:
                    print("Private test-object journal", log.name)
                    raise RuntimeError("Cleanup incomplete")
                Path(log.name).unlink()


if __name__ == "__main__":
    try:
        run()
    except Exception as exc:
        print("Direct chat QA failed", type(exc).__name__, getattr(exc, "status", ""),
              [(frame.name, frame.lineno) for frame in traceback.extract_tb(exc.__traceback__)[-5:]])
        raise SystemExit(1) from None
