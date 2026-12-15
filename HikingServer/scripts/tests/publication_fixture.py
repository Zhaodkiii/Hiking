"""Run from HikingServer with .venv/bin/python scripts/tests/publication_fixture.py <env.json>.

Loopback-only iOS acceptance fixture. Uses in-memory Django, OSS and broker.
Pass the generated values to HikingRoutePublicationEndToEndTests. No live data.
"""
import base64
import json
import os
import sys
from io import BytesIO
from pathlib import Path
from unittest.mock import patch
from uuid import uuid4
from wsgiref.simple_server import make_server


def activity_sample(fixture, cursor):
    from PIL import Image

    from hiking_records.models import HikingRevisionFile, HikingUploadSession

    activity, points, _, images = fixture.activity_fixture(cursor=cursor)
    revision = activity.revisions.get()
    revision.snapshot_uuid = uuid4()
    manifest = revision.manifest
    manifest.update(activity_type="hiking", started_at="2026-12-10T00:00:00Z",
                    ended_at="2026-12-10T01:00:00Z", active_s=3600, elapsed_s=3600, distance_m=410,
                    stats_algorithm_version="1", track_file_id=str(revision.track_upload.file_uuid), events=[])
    for i in range(3):
        points.append(str(uuid4()))
        manifest["waypoints"].append(dict(manifest["waypoints"][0], waypoint_id=points[-1],
                                           name=f"标记 {i+3}", lon=114.0102 + i * .0005))
    for i, item in enumerate(manifest["waypoints"]):
        item.update(object_revision=1, sequence=i)
    for i in range(2, 8):
        data = BytesIO()
        Image.new("RGB", (100, 80), (25 * i, 40, 72)).save(data, "JPEG")
        image = fixture.upload(activity, data.getvalue(),
                               HikingUploadSession.Purpose.PHOTO, "image/jpeg", "jpg")
        images.append(image)
        HikingRevisionFile.objects.create(revision=revision, upload=image)
        manifest["attachments"].append({
            "attachment_id": str(uuid4()), "file_id": str(image.file_uuid),
            "role": "waypoint_photo" if i == 2 else "activity_photo",
            "waypoint_id": points[0] if i == 2 else None,
        })
    for i, (item, image) in enumerate(zip(manifest["attachments"], images, strict=True)):
        item.update(object_revision=1, sort_order=i, size_bytes=image.size_bytes,
                    sha256=image.sha256, mime_type=image.mime_type)
    revision.save()
    return activity, points, images


def benchmark(fixture):
    """Isolated service timings, excluding network, broker and device scheduling."""
    from time import perf_counter

    from hiking_routes.models import RoutePublicationJob, RouteVersion
    from hiking_routes.publication_jobs import process_job

    accepted, published = [], []
    for i in range(101):
        activity, _, images = activity_sample(fixture, i + 1)
        fixture.prepare_images(images)
        preview = fixture.data(fixture.preview(activity_id=str(activity.uuid), source_revision=1), 201)
        start = perf_counter()
        job = fixture.data(fixture.publish(preview), 202)
        after = perf_counter()
        process_job(RoutePublicationJob.objects.values_list("pk", flat=True).get(uuid=job["job_id"]))
        end = perf_counter()
        assert RouteVersion.objects.count() == i + 1
        if i:  # one warm-up
            accepted.append((after - start) * 1000)
            published.append((end - after) * 1000)
    for label, samples in [("accept", accepted), ("ready_to_publish", published)]:
        print(f"{label} N={len(samples)} p95_ms={sorted(samples)[94]:.2f}")


def offline_versions(fixture):
    """Provide a second, independent route to exercise interrupted offline updates."""
    from hiking_routes.models import RouteVersionFile

    gpx = ('<gpx><wpt lat="27" lon="114.002"><name>步道</name></wpt><trk>'
           '<trkseg><trkpt lon="114" lat="27"/><trkpt lon="114.005" lat="27"/></trkseg>'
           '<trkseg><trkpt lon="114.01" lat="27"/><trkpt lon="114.02" lat="27"/></trkseg>'
           '</trk></gpx>')
    first = fixture.data(fixture.publish(fixture.data(fixture.preview(gpx=gpx), 201)), 201)
    next_preview = fixture.data(fixture.preview(
        gpx=gpx.replace("114.02", "114.03"), route_id=first["id"], expected_version_id=first["version_id"],
    ), 201)
    second = fixture.data(fixture.publish(next_preview), 201)
    keys = {row.final_key: str(row.uuid) for row in RouteVersionFile.objects.filter(version__route__uuid=first["id"])}
    data = {uid: base64.b64encode(fixture.storage.objects[key]).decode() for key, uid in keys.items()}
    sign = fixture.storage.sign_url

    def offline_link(method, key, ttl, **options):
        if method == "GET" and key in keys:
            return f"https://hk23-fixture.aliyuncs.com/{keys[key]}"
        return sign(method, key, ttl, **options)

    fixture.storage.sign_url = offline_link
    return {"HIKING_ROUTES_E2E_V1": first["version_id"], "HIKING_ROUTES_E2E_V2": second["version_id"],
            "HK23_OFFLINE_OBJECTS": json.dumps(data)}


def main(output):
    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
    os.environ["DJANGO_SETTINGS_MODULE"] = "hiking_server.test_settings"
    import django
    django.setup()
    from django.conf import settings
    from django.core.management import call_command
    from django.core.wsgi import get_wsgi_application
    from django.utils import timezone
    from django.utils.dateparse import parse_datetime
    from rest_framework_simplejwt.tokens import AccessToken

    from hiking_records import pending_snapshots
    from hiking_records.models import (
        PendingActivitySnapshot,
    )
    from hiking_routes.models import RoutePublicationJob, RouteVersion
    from hiking_routes.publication_jobs import process_job
    from hiking_routes.test_s4_publication import UserRoutePublicationTests

    if settings.DATABASES["default"]["NAME"] != ":memory:" or settings.CELERY_BROKER_URL != "memory://":
        raise RuntimeError("Requires isolated test settings")
    settings.ALIYUN_OSS_BUCKET = "s4-test"
    settings.HIKING_OSS_ENV = "test"
    settings.ALLOWED_HOSTS = ["localhost", "127.0.0.1", "testserver"]
    call_command("migrate", run_syncdb=True, verbosity=0)
    fixture = UserRoutePublicationTests()
    fixture.client = fixture.client_class()
    fixture.setUp()

    def missing_head(key):
        from oss2.exceptions import NotFound
        raise NotFound(404, {}, b"", {"Code": "NoSuchKey"})

    # The final two sessions exist, but neither PUT has arrived yet.
    fixture.storage.head_object = missing_head
    if output == Path("--benchmark"):
        try:
            benchmark(fixture)
        finally:
            fixture.doCleanups()
        return
    activity, points, images = activity_sample(fixture, 1)
    revision = activity.revisions.get()
    manifest = revision.manifest
    # Simulate a worker restart after both variants of the first image committed.
    fixture.prepare_images(images[:1])
    with patch.object(fixture.storage, "get_object", wraps=fixture.storage.get_object) as first_reads:
        fixture.prepare_images(images[:6])
        assert not any(call.args[0] == images[0].final_key for call in first_reads.call_args_list)
    # Snapshot the same local preview the author approved before the last two uploads.
    preview = fixture.data(fixture.preview(activity_id=str(activity.uuid), source_revision=1), 201)
    assert len(preview["waypoints"]) == 5 and len(preview["photos"]) == 8
    activity.started_at = parse_datetime(manifest["started_at"])
    activity.ended_at = parse_datetime(manifest["ended_at"])
    activity.sync_revision = 0
    activity.save()
    snapshot = revision.snapshot_uuid
    from hiking_routes.models import UserRoutePreview
    UserRoutePreview.objects.all().delete()
    revision.revision_files.all().delete()
    revision.delete()
    missing = []
    for image in images[6:]:
        missing.append((image, image.file))
        image.file = None
        image.ready_at = None
        image.save()
    body = {
        "revision": {**manifest, "snapshot_id": str(snapshot), "base_revision": 0,
                     "waypoint_ids": points,
                     "attachment_ids": [a["attachment_id"] for a in manifest["attachments"]]},
        "waypoints": [{**item, "location_source": "recorded", "object_revision": 0}
                      for item in manifest["waypoints"]],
        "attachments": [dict(item, object_revision=0, client_file_uuid=str(image.client_file_uuid))
                        for item, image in zip(manifest["attachments"], images, strict=True)],
    }
    for item in body["attachments"]:
        del item["file_id"]
    for key in ("waypoints", "attachments", "activity_type"):
        del body["revision"][key]
    endpoint = f"/api/v1/hiking/activities/{activity.uuid}/pending-snapshots/{snapshot}/"
    response = fixture.client.put(endpoint, body, format="json", HTTP_IDEMPOTENCY_KEY=str(snapshot))
    if response.status_code not in (200, 201, 202) or response.data["data"]["ready_count"] != 6:
        raise RuntimeError(response.data)
    row = PendingActivitySnapshot.objects.get()
    with make_server("127.0.0.1", 0, get_wsgi_application()) as server:
        server.timeout = .2
        payload = {
            "HIKING_ROUTES_E2E_URL": f"http://127.0.0.1:{server.server_port}/",
            "HIKING_ROUTES_E2E_AUTHOR_TOKEN": str(AccessToken.for_user(fixture.author)),
            "HIKING_ROUTES_E2E_ACTIVITY": str(activity.uuid),
            "HIKING_ROUTES_E2E_DESTINATION": str(fixture.destination.uuid),
            "HIKING_ROUTES_E2E_SNAPSHOT": str(snapshot),
            "HIKING_ROUTES_E2E_PREVIEW": json.dumps(preview),
            **offline_versions(fixture),
        }
        with os.fdopen(os.open(output, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "w") as fp:
            json.dump(payload, fp)
        print("Fixture ready", server.server_port, flush=True)
        try:
            pending = iter(missing)
            variants = iter(images[6:])
            while True:
                server.handle_request()
                for job in RoutePublicationJob.objects.filter(state__in=["waiting_source", "waiting_media", "retry_wait"],
                                                               next_at__lte=timezone.now()):
                    with (
                        patch.object(fixture.storage, "get_object", wraps=fixture.storage.get_object) as reads,
                        patch.object(fixture.storage, "put_object", wraps=fixture.storage.put_object) as writes,
                        patch("hiking_records.photo_assets.image_derivatives") as encode,
                    ):
                        process_job(job.pk)
                        encode.assert_not_called()
                        for op in (reads, writes):
                            assert not any(call.args[0].endswith(".jpg") for call in op.call_args_list)
                    job.refresh_from_db()
                    versions = RouteVersion.objects.exclude(route__versions__uuid=payload["HIKING_ROUTES_E2E_V1"])
                    assert versions.count() == int(job.state == "published")
                    if job.state == "published":
                        version = versions.get()
                        assert version.offline_files.filter(role="photo").count() == 8
                        assert version.offline_files.filter(role="thumbnail").count() == 8
                        assert job.progress["ready_public_photos"] == 8
                        assert job.progress["public_waypoints"] == 5
                        print("published 5 markers 8 photos 1 version, zero JPEG GET/PUT/encode", flush=True)
                    if job.state == "waiting_source":
                        print("waiting_source", job.progress["uploaded"], flush=True)
                        image, file = next(pending)
                        image.file, image.ready_at = file, timezone.now()
                        image.save()
                        PendingActivitySnapshot.objects.filter(pk=row.pk).update(next_at=timezone.now())
                        pending_snapshots.process(row.pk)
                    if job.state == "waiting_media":
                        print("waiting_media", job.progress["ready_public_photos"], flush=True)
                        fixture.prepare_images([next(variants)])
        finally:
            output.unlink(missing_ok=True)
            fixture.doCleanups()


if __name__ == "__main__":
    main(Path(sys.argv[1]))
