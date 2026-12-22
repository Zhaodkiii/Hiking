"""Read-only review of a bounded route inventory. Never issue object operations."""

import hashlib
import json
import re
from datetime import timedelta
from pathlib import Path

from django.conf import settings
from django.core.management.base import BaseCommand, CommandError
from django.db.models import Q
from django.utils import timezone
from django.utils.dateparse import parse_datetime

from file_manager.models import ManagedFile
from hiking_records.models import HikingUploadSession
from hiking_routes.models import RouteVersionFile


def inspect_inventory(objects, previous=None, *, now=None):
    now = now or timezone.now()
    if len(objects) > 500:
        raise ValueError("Use batches of at most 500")
    bucket = settings.ALIYUN_OSS_BUCKET
    prefix = f"hiking/{settings.HIKING_OSS_ENV}/routes/"
    # Only generated manifests and tracks. Images, originals, staging paths and
    # all unknown namespaces remain protected even without any DB references.
    pattern = re.compile(
        re.escape(prefix)
        + r"[0-9a-f-]{36}/versions/[0-9a-f-]{36}/[0-9a-f]{64}/(?:track\.geojson|waypoints\.json|offline/manifest\.json)"
    )
    keys = {obj["key"] for obj in objects}
    protected = set(
        RouteVersionFile.objects.filter(final_key__in=keys).values_list(
            "final_key", flat=True
        )
    )
    protected.update(
        ManagedFile.objects.using("default")
        .filter(object_key__in=keys)
        .values_list("object_key", flat=True)
    )
    for stage, final in (
        HikingUploadSession.objects.using("default")
        .filter(Q(staging_key__in=keys) | Q(final_key__in=keys))
        .values_list("staging_key", "final_key")
    ):
        protected.update([stage, final])
    prior = {
        item["digest"]: item["first_seen"]
        for item in (previous or {}).get("rows", [])
        if item.get("first_seen")
    }
    rows = []
    for obj in objects:
        key = obj["key"]
        digest = hashlib.sha256(
            json.dumps(
                [obj["bucket"], key, obj["version"]], separators=(",", ":")
            ).encode()
        ).hexdigest()
        entry = {"digest": digest, "result": "protected"}
        if (
            obj["bucket"] == bucket
            and bucket
            and key not in protected
            and obj["version"]
            and pattern.fullmatch(key)
        ):
            first = parse_datetime(prior[digest]) if digest in prior else now
            if not first or first > now:
                raise ValueError("Invalid observation time")
            entry.update(
                first_seen=first.isoformat(),
                result="review_only" if now - first >= timedelta(days=7) else "grace",
            )
        rows.append(entry)
    return {"dry_run": True, "rows": rows}


class Command(BaseCommand):
    help = "只读核查线路对象清单，输出匿名指纹。复扫重新核对所有引用，不签发删除操作。"

    def add_arguments(self, parser):
        parser.add_argument("inventory", type=Path)
        parser.add_argument("--previous", type=Path)

    def handle(self, *args, **options):
        try:
            previous = options.get("previous")
            result = inspect_inventory(
                json.loads(options["inventory"].read_text()),
                json.loads(previous.read_text()) if previous else None,
            )
        except (KeyError, TypeError, AttributeError, ValueError, OSError) as exc:
            raise CommandError(
                "请检查本地 JSON 清单与历史扫描记录。单批最多 500 条。"
            ) from exc
        self.stdout.write(json.dumps(result))
