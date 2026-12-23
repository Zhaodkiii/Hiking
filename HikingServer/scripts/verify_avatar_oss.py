"""Run from HikingServer with .venv/bin/python -m scripts.verify_avatar_oss.

Real private OSS traffic, a synthetic 1024px JPEG and a disposable local user.
No production account is accessed. No signed URLs or media keys are printed.
"""
import base64
import hashlib
from io import BytesIO
from time import perf_counter
import traceback
from uuid import uuid4
from unittest.mock import patch

from PIL import Image
import requests

from scripts.hk31_oss_qa import isolated_oss

ROOT = "/api/v1/accounts/me/avatar/"


def fixture():
    photo = Image.effect_noise((1024, 1024), 40).convert("RGB")
    exif = Image.Exif()
    exif[0x010E] = "hk31-test-description"
    out = BytesIO()
    photo.save(out, "JPEG", quality=86, exif=exif)
    return out.getvalue()


def run():
    with isolated_oss() as (client, track), requests.Session() as session:
        from accounts import avatars
        from common.oss_direct import worker_bucket

        def post(path, data, expected):
            reply = client.post(ROOT + path, data, format="json", HTTP_IDEMPOTENCY_KEY=str(uuid4()))
            if reply.status_code != expected:
                raise RuntimeError("Unexpected response status")
            return reply.json()["data"]

        def elapsed(since):
            return round((perf_counter() - since) * 1000, 1)

        data = fixture()
        body = dict(expected_revision="0", mime="image/jpeg", width=1024, height=1024,
                    byte_count=len(data), sha256=hashlib.sha256(data).hexdigest(),
                    md5_base64=base64.b64encode(hashlib.md5(data).digest()).decode())
        # Open the profile first, as the editor does. Exclude initial Django
        # URL import and app assembly from the upload stopwatch.
        assert client.get(ROOT).json()["data"]["current"] is None
        start = perf_counter()
        op = post("uploads/", body, 201)
        grant = op["upload"]
        key = track(grant["url"])
        print("AVATAR_CREATE_MS", elapsed(start), "bytes", len(data), flush=True)
        t = perf_counter()
        res = session.put(grant["url"], data=data, headers=grant["headers"],
                          timeout=25, allow_redirects=False)
        if res.status_code != 200:
            print("AVATAR_PUT_FAILED", res.status_code)
            raise RuntimeError("Upload failed")
        print("AVATAR_PUT_MS", elapsed(t), flush=True)
        t = perf_counter()
        complete = post(f"uploads/{op['upload_id']}/complete/", {"uploaded": True}, 202)
        assert complete["state"] == "verifying"
        print("AVATAR_ACK_MS", elapsed(t), flush=True)
        t = perf_counter()
        # An in-memory broker does not have a separate process. Run the
        # identical worker after the ACK, inside the disposable test database.
        storage = worker_bucket()
        get = storage.get_object
        metadata_sizes = []

        def observe(key, **kwargs):
            if kwargs.get("process") != "image/info":
                raise AssertionError("Unexpected source GET")
            obj = get(key, **kwargs)
            metadata_sizes.append(obj.content_length)
            return obj

        with patch.object(avatars, "worker_bucket", return_value=storage), \
                patch.object(storage, "get_object", observe), \
                patch.object(storage, "put_object", side_effect=AssertionError("Duplicate PUT")), \
                patch.object(storage, "head_object", side_effect=AssertionError("Redundant HEAD")):
            avatars.process(op["upload_id"])
        print("AVATAR_TASK_MS", elapsed(t), "through_task_ms", elapsed(start),
              "metadata_bytes", metadata_sizes, flush=True)
        profile = client.get(ROOT).json()["data"]
        assert profile["last_result"]["state"] == "active"
        assert worker_bucket().get_object_acl(key).acl == "private"
        for slot, edge in (("small_url", 128), ("large_url", 512)):
            url = profile["current"][slot]
            assert "x-oss-process" in url and track(url) == key
            t = perf_counter()
            result = session.get(url, timeout=25, allow_redirects=False)
            if result.status_code != 200:
                print("AVATAR_GET_FAILED", result.status_code)
                raise RuntimeError("Image processing failed")
            with Image.open(BytesIO(result.content), formats=["JPEG"]) as image:
                image.load()
                assert image.size == (edge, edge) and not image.getexif()
                assert b"hk31-test-description" not in result.content
            print("AVATAR_GET_MS", elapsed(t), "edge", edge, "bytes", len(result.content),
                  "exif_stripped", True, flush=True)


if __name__ == "__main__":
    try:
        run()
    except Exception as exc:
        print("Avatar QA failed", type(exc).__name__, getattr(exc, "status", ""),
              [(frame.name, frame.lineno) for frame in traceback.extract_tb(exc.__traceback__)[-4:]])
        raise SystemExit(1) from None
