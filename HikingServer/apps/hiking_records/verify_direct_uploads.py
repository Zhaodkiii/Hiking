"""Opt in via .venv/bin/python -m apps.hiking_records.verify_direct_uploads.

One isolated recipient/owner, local DRF, actual TLS object transfers, no production rows.
Only generated inputs are sent. Never print errors containing signed URLs.
"""
import base64
import gzip
import hashlib
import json
from io import BytesIO
from time import perf_counter
from uuid import uuid4

from scripts.hk31_oss_qa import isolated_oss


def exercise(client, track):
    import requests
    from django.test import TestCase, override_settings
    from PIL import Image
    from hiking_records.models import HikingUploadSession
    from hiking_records.tasks import verify_activity_file
    from hiking_records.storage import sign_get
    from hiking_routes.models import Destination, RouteFileOperation, RouteVersionFile
    from hiking_routes.tasks import execute_file_operation

    root = "/api/v1/hiking/"
    activity = str(uuid4())
    replay_checks = []

    def post(path, body, status, **headers):
        response = client.post(root + path, body, format="json", **headers)
        if response.status_code != status:
            print("Unexpected HTTP", response.status_code)
            raise ValueError("Unexpected status")
        return response.json()["data"]

    def put(label, body, grant):
        track(grant["url"])
        start = perf_counter()
        response = requests.put(grant["url"], data=body, headers=grant["headers"],
                                timeout=(8, 30), allow_redirects=False)
        print(label, "bytes", len(body), "put_ms", round(1000 * (perf_counter() - start)), "HTTP", response.status_code)
        assert response.status_code == 200
        if label.startswith("activity_"):
            replay_checks.append((label, body, grant))

    def complete(purpose, mime, body):
        begin = perf_counter()
        extra = {}
        if purpose == "activity_photo":
            extra["content_md5"] = base64.b64encode(hashlib.md5(body).digest()).decode("ascii")
        grant = post("uploads/", dict(**extra,
            activity_id=activity, purpose=purpose, mime_type=mime, client_file_uuid=str(uuid4()),
            size_bytes=len(body), sha256=hashlib.sha256(body).hexdigest()), 201)
        put(purpose, body, grant)
        path = "uploads/" + grant["upload_id"] + "/"
        start = perf_counter()
        assert post(path + "complete/", {}, 202)["state"] == "verifying"
        accepted = perf_counter()
        upload = HikingUploadSession.objects.get(uuid=grant["upload_id"])
        with TestCase.captureOnCommitCallbacks(execute=True):
            verify_activity_file(upload.pk)
        result = client.get(root + path).json()["data"]
        assert result["state"] == "ready" and result["file_id"] == grant["file_id"]
        if purpose == "activity_photo":
            assert result["processed_metadata"] == {"width": 1280, "height": 960}
        else:
            assert result["processed_metadata"]["point_count"] == 2
        print(purpose, "confirm_ms", round(1000*(accepted-start)), "worker_and_get_ms",
              round(1000*(perf_counter()-accepted)), "total_ms", round(1000*(perf_counter()-begin)))
        if purpose == "activity_photo":
            upload.refresh_from_db()
            url = sign_get(upload, preview_thumbnail=True)
            track(url)
            thumb = requests.get(url, allow_redirects=False, timeout=(8, 30))
            print("activity_thumbnail", "HTTP", thumb.status_code, "bytes", len(thumb.content))
            assert thumb.status_code == 200 and len(thumb.content) < len(body)
            assert "no-store" in thumb.headers.get("Cache-Control", "")
            with Image.open(BytesIO(thumb.content)) as image:
                assert max(image.size) == 450 and not image.getexif()

    def operation(path, fields):
        begin = perf_counter()
        key = str(uuid4())
        job = post(path, fields, 202, HTTP_IDEMPOTENCY_KEY=key)
        accepted = perf_counter()
        pk = RouteFileOperation.objects.get(uuid=job["operation_id"]).pk
        with TestCase.captureOnCommitCallbacks(execute=True):
            execute_file_operation(pk)
        result = client.get(root + path + "operations/by-key/", HTTP_IDEMPOTENCY_KEY=key)
        print(path, "accept_ms", round(1000*(accepted-begin)), "total_ms", round(1000*(perf_counter()-begin)),
              "HTTP", result.status_code)
        assert result.status_code == 200
        return result.json()["data"]

    sample = BytesIO()
    Image.effect_noise((1280, 960), 42).convert("RGB").save(sample, "JPEG", quality=82)
    complete("activity_photo", "image/jpeg", sample.getvalue())
    track_bytes = gzip.compress(json.dumps({
        "schema_version": 1, "activity_id": activity, "revision": 1, "source": "gpx_import",
        "segments": [{"id": "sample", "start_reason": "start",
                      "points": [{"seq": 0, "lat": 27, "lon": 114}, {"seq": 1, "lat": 27, "lon": 114.01}]}],
    }).encode())
    complete("activity_track", "application/gzip", track_bytes)
    gpx = b'<gpx version="1.1"><rte><rtept lon="114" lat="27"/><rtept lon="114.01" lat="27"/></rte></gpx>'
    details = post("route-gpx-uploads/", {"size_bytes": len(gpx), "sha256": hashlib.sha256(gpx).hexdigest()}, 201)
    put("gpx", gpx, details)
    with override_settings(HIKING_TEST_GEO_STORE=None):
        destination = Destination.objects.create(
            name="Test destination", region_code="CN-JX-PX", status="published", revision=1,
        )
        preview = operation("route-previews/", dict(destination_id=str(destination.uuid), gpx_token=details["token"],
                                                   title="Generated sample", difficulty="moderate", route_type="point_to_point"))
        result = operation("route-publications/", {"preview_id": preview["preview_id"]})
        assert result["distance_m"] == preview["distance_m"] and result["distance_m"] > 0
        assert RouteVersionFile.objects.filter(version__uuid=result["version_id"]).exists()
        print("ROUTE_FILES", RouteVersionFile.objects.count())

    # Exercise server-enforced no-overwrite on disposable test keys only.
    # A versioned bucket may silently ignore that header and must not pass QA.
    for label, body, grant in replay_checks:
        response = requests.put(grant["url"], data=body, headers=grant["headers"],
                                timeout=(8, 30), allow_redirects=False)
        print(label, "replay_http", response.status_code)
        assert response.status_code == 409


if __name__ == "__main__":
    try:
        with isolated_oss() as ctx:
            exercise(*ctx)
    except Exception as error:
        import traceback
        print("QA failure", type(error).__name__, "line", traceback.extract_tb(error.__traceback__)[-1].lineno)
        raise SystemExit(1)
