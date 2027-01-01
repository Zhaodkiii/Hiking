"""Read back each private OSS track from a local three-simulator session, without printing signed links."""
import gzip
import hashlib
import json
import os
from uuid import UUID

from django.conf import settings
from hiking_records.crew_storage import direct_key
from hiking_records.models import CrewReplay
from common.oss_direct import worker_bucket

assert settings.HIKING_OSS_ENV == "dev" and settings.DATABASES["default"]["NAME"] == "hiking_local"
plan = UUID(os.environ["CREW_PLAN"])
rows = CrewReplay.objects.filter(member__room__plan__uuid=plan, member__room__plan__visibility="invite",
                                 member__room__plan__title__startswith="武功山三机联测 ",
                                 revoked=False).select_related("activity").order_by("-pk")
owners = set()
for row in rows:
    owner = row.activity.owner_id
    if owner in owners:
        continue
    owners.add(owner)
    assert row.finished and not row.chunks.exists() and not row.samples
    payload = worker_bucket().get_object(direct_key(row, row.direct["slot"])).read()
    assert hashlib.sha256(payload).hexdigest() == row.direct["blob"]["sha"]
    data = json.loads(gzip.decompress(payload))
    assert row.activity.uuid == UUID(data["id"])
    photos = [uid for marker in data["markers"] for uid in marker["photos"]]
    assert len(data["points"]) > 5 and len(data["markers"]) == 2 and len(photos) == 1
    uploads = row.activity.uploads.filter(purpose="activity_photo")
    assert uploads.count() == 1 and uploads.filter(file_uuid=photos[0], file__isnull=False).exists()
    print(owner, row.activity.uuid, len(payload), "bytes", len(data["points"]), "points",
          len(data["markers"]), "markers", len(photos), "photo", "version", row.version)
assert len(owners) == 3
