"""Append-only hot chunks and a private, expiring cold copy of the same authorized points."""

import json
import logging
import zlib
from datetime import timedelta

from django.conf import settings
from django.db import models, transaction
from django.utils.timezone import now

from common.oss_direct import worker_bucket

from .models import CrewReplay

log = logging.getLogger(__name__)


def pack(points):
    return zlib.compress(json.dumps(points, separators=(",", ":")).encode(), 1)


def key(row):
    return f"hiking/{settings.HIKING_OSS_ENV}/private/activities/{row.activity.uuid}/crew/{row.pk}.json.z"


def direct_key(row, slot):
    return key(row).removesuffix(".json.z") + f"-{slot}.json.gz"


def unpack(row, after=0):
    if row.archived:
        blobs = [worker_bucket().get_object(key(row)).read()]
    else:
        blobs = list(
            row.chunks.filter(end__gt=after, end__lte=row.last_stamp)
            .order_by("end")
            .values_list("samples", flat=True)
        )
        if row.samples:  # pre-migration prefix
            blobs.insert(0, row.samples)
        if after < row.last_stamp and not blobs:
            # The archive worker may have committed between the two queries.
            row.refresh_from_db()
            if row.archived and not row.revoked:
                return unpack(row, after)
    return [
        p for blob in blobs for p in json.loads(zlib.decompress(blob)) if p[0] > after
    ]


def archive(row):
    points = unpack(row)
    if len(points) != row.sample_count or not points:
        return
    bucket = worker_bucket()
    blob = pack(points)
    path = key(row)
    bucket.put_object(path, blob, headers={"x-oss-object-acl": "private"})
    if bucket.get_object(path).read() != blob:
        raise OSError("crew archive verification failed")
    with transaction.atomic():
        changed = CrewReplay.objects.filter(
            pk=row.pk,
            revoked=False,
            archived=False,
            expires__gt=now(),
            version=row.version,
        ).update(archived=True, samples=b"")
        if changed:
            row.chunks.all().delete()
        elif not CrewReplay.objects.filter(pk=row.pk, archived=True).exists():
            bucket.delete_object(path)


def maintain():
    rows = CrewReplay.objects.select_related("activity")
    for row in rows.exclude(direct={}).filter(
        models.Q(revoked=True) | models.Q(expires__lte=now()) | models.Q(activity__deleted_at__isnull=False)
    )[:100]:
        try:
            for slot in (0, 1):
                worker_bucket().delete_object(direct_key(row, slot))
            rows.filter(pk=row.pk).update(direct={})
        except Exception:
            log.exception("Crew snapshot cleanup failed for %s", row.pk)
    # A worker may have completed PUT but crashed before recording the verification.
    may_have_object = models.Q(archived=True) | models.Q(
        finished_at__lt=now() - timedelta(minutes=10), sample_count__gt=0
    )
    for row in rows.filter(may_have_object).filter(
        models.Q(revoked=True)
        | models.Q(expires__lte=now())
        | models.Q(activity__deleted_at__isnull=False)
    )[:100]:
        try:
            worker_bucket().delete_object(key(row))
            CrewReplay.objects.filter(pk=row.pk).update(
                archived=False, sample_count=0, last_stamp=0
            )
        except Exception:
            log.exception("Crew archive cleanup failed for %s", row.pk)
    rows.filter(expires__lte=now(), direct={}).exclude(may_have_object).delete()
    for row in rows.filter(
        archived=False,
        revoked=False,
        finished=True,
        sample_count__gt=0,
        activity__deleted_at=None,
        finished_at__lt=now() - timedelta(minutes=10),
        expires__gt=now(),
    ).order_by("finished_at")[:20]:
        try:
            archive(row)
        except Exception:
            log.exception("Crew archive failed, retaining chunks for %s", row.pk)
