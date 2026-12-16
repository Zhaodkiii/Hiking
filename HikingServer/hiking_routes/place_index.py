"""Derived spatial memberships. Never change an activity's sync head or publish private geometry."""
import logging
from datetime import timedelta

from django.db import transaction
from django.db.models import F, Q
from django.utils.timezone import now

from hiking_records.models import HikingActivity, HikingActivityRevision
from .geometry import Track
from .geo_store import route_profile
from .models import Destination, Route, SpatialJob, TrackIndex, TrackPlace
from .services import fingerprint, intersects, published_routes, visible_destinations

log = logging.getLogger(__name__)
ROLES = {"start": "start_hit", "end": "end_hit", "via": "via"}


def current_links():
    return TrackPlace.objects.filter(destination__status="published").filter(
        Q(boundary_id=F("destination__active_boundary_id"),
          boundary_revision=F("destination__active_boundary__revision"))
        | Q(boundary=None, destination__active_boundary=None)
    )


def roles(link):
    return {field: getattr(link, field) for field in
            ("start_hit", "end_hit", "via", "primary", "inside_m", "coverage_ratio")}


def memberships(segments, destinations, primary_id=None, infer=False):
    track = Track(segments)
    rows = []
    for dest in destinations:
        boundary = dest.active_boundary
        info = track.evidence(boundary) if boundary and boundary.geometry and segments else {}
        primary = dest.uuid == primary_id
        via = info.get("inside_m", 0) >= 500
        if not (via or primary or info.get("start_hit") or info.get("end_hit")):
            continue
        rows.append(TrackPlace(
            destination=dest, boundary=boundary, boundary_revision=boundary.revision if boundary else None,
            start_hit=info.get("start_hit", False), end_hit=info.get("end_hit", False),
            via=via, primary=primary, inside_m=info.get("inside_m", 0),
            coverage_ratio=info.get("coverage_ratio"),
        ))
    rows.sort(key=lambda row: row.inside_m, reverse=True)
    if infer and not primary_id and rows and (rows[0].coverage_ratio or 0) >= 0.6:
        rows[0].primary = True
    return rows


def private_track(activity):
    head = HikingActivityRevision.objects.select_related("track_upload__file").get(
        activity=activity, revision=activity.sync_revision, kind="upsert")
    upload = head.track_upload
    summary = {k: head.manifest.get(k) or 0 for k in ("distance_m", "ascent_m", "active_s")}
    if head.owner_id != activity.owner_id:
        raise ValueError("Activity owner mismatch")
    if not upload:
        return {}, summary
    if (upload.owner_id != activity.owner_id or upload.activity_id != activity.pk
            or upload.purpose != upload.Purpose.TRACK or not upload.file_id
            or upload.file.user_id != activity.owner_id or upload.file.is_deleted):
        raise ValueError("Invalid private track reference")
    return upload.processed_metadata["place_profile"], summary


def enqueue(kind, pk):
    SpatialJob.objects.update_or_create(kind=kind, object_id=pk, defaults={
        "due": now(), "attempts": 0, "cursor": 0,
    })


def remember_destination(sender, instance, **kwargs):
    instance._old_location = None if instance._state.adding else sender.objects.filter(
        pk=instance.pk).values_list("active_boundary_id", "status").first()


def schedule_change(sender, instance, raw, **kwargs):
    if raw:
        return
    if sender is Destination:
        if instance._old_location != (instance.active_boundary_id, instance.status):
            enqueue("destination", instance.pk)
    elif sender is Route:
        enqueue("route", instance.pk)
    elif instance.sync_revision:
        enqueue("activity", instance.pk)


def _match(index):
    condition = Q(pk__in=[])
    if index.assigned:
        condition |= Q(uuid=index.assigned)
    if index.min_lon is not None:
        condition |= intersects((index.min_lon, index.min_lat, index.max_lon, index.max_lat),
                                "active_boundary__")
    destinations = visible_destinations().filter(condition).select_related("active_boundary").order_by("pk")
    links = memberships(index.samples, destinations, index.assigned, index.infer_primary)
    index.places.all().delete()
    for link in links:
        link.source = index
    TrackPlace.objects.bulk_create(links)


def _source(job):
    if job.kind == "activity":
        activity = HikingActivity.objects.filter(pk=job.object_id, deleted_at=None,
                                                  status="finished", sync_revision__gt=0).first()
        if not activity:
            TrackIndex.objects.filter(activity_id=job.object_id).delete()
            return 0
        data, summary = private_track(activity)
        key = {"activity": activity}
        revision = activity.sync_revision
        assigned = activity.destination_id
        infer = activity.destination_assignment == "pending"
    else:
        route = published_routes().filter(pk=job.object_id, published_version__demo=False).first()
        old = TrackIndex.objects.filter(version__route_id=job.object_id)
        if not route:
            old.delete()
            return 0
        version = route.published_version
        old.exclude(version=version).delete()
        key = {"version": version}
        data, summary = route_profile(version), {}
        revision, assigned, infer = version.version_no, getattr(route.destination, "uuid", None), False
    digest = fingerprint([data, str(assigned), infer])
    index = TrackIndex.objects.select_for_update().filter(**key).first()
    if index and index.source_hash == digest:
        index.summary, index.revision = summary, revision
        index.save(update_fields=["summary", "revision"])
        return 0
    index = index or TrackIndex(**key)
    index.source_hash, index.revision, index.summary = digest, revision, summary
    index.assigned, index.infer_primary = assigned, infer
    index.min_lon, index.min_lat, index.max_lon, index.max_lat = data.get("bounds", [None]*4)
    index.start_lon, index.start_lat = data.get("start", [None, None])
    index.end_lon, index.end_lat = data.get("end", [None, None])
    index.samples = data.get("samples", [])
    index.save()
    _match(index)
    return 1


def _destination(job, batch):
    dest = Destination.objects.select_related("active_boundary").filter(pk=job.object_id).first()
    if not dest:
        return 0, True
    boundary = dest.active_boundary
    # Page each index separately. A national catalogue must not turn a local edit
    # into a full scan through a disjunction of unrelated indexes.
    ids = set(TrackPlace.objects.filter(destination=dest, source_id__gt=job.cursor)
              .order_by("source_id").values_list("source_id", flat=True)[:batch])
    tracks = TrackIndex.objects.filter(pk__gt=job.cursor).order_by("pk")
    ids.update(tracks.filter(assigned=dest.uuid).values_list("pk", flat=True)[:batch])
    if boundary and boundary.min_lon is not None and dest.status == "published":
        bounds = (boundary.min_lon, boundary.min_lat, boundary.max_lon, boundary.max_lat)
        ids.update(tracks.filter(intersects(bounds)).values_list("pk", flat=True)[:batch])
    page = sorted(ids)[:batch]
    for index in TrackIndex.objects.select_for_update().filter(pk__in=page).order_by("pk"):
        # Only reclip this place. Retain every unrelated link and its evidence.
        index.places.filter(destination=dest).delete()
        if dest.status == "published":
            for link in memberships(index.samples, [dest], index.assigned):
                link.source = index
                link.save()
        if index.infer_primary and not index.assigned:
            best = current_links().filter(source=index).order_by("-inside_m", "destination_id").first()
            index.places.filter(primary=True).update(primary=False)
            if best and (best.coverage_ratio or 0) >= 0.6:
                index.places.filter(pk=best.pk).update(primary=True)
    if page:
        job.cursor = page[-1]
    return len(page), len(page) < batch


def drain(limit=None):
    """Bound each transaction and resume durable jobs after a worker crash."""
    indexed = failed = work = 0
    while limit is None or work < limit:
        with transaction.atomic():
            job = (SpatialJob.objects.select_for_update(skip_locked=True).filter(due__lte=now())
                   .order_by("due", "pk").first())
            if not job:
                break
            try:
                with transaction.atomic():
                    if job.kind == "destination":
                        count, finished = _destination(job, min(100, limit-work) if limit else 100)
                    else:
                        count, finished = _source(job), True
            except Exception:
                log.exception("Spatial job %s %s failed", job.kind, job.object_id)
                job.attempts += 1
                job.due = now() + timedelta(seconds=min(3600, 2**min(job.attempts, 12)))
                job.save(update_fields=["attempts", "due"])
                failed += 1
                work += 1
                continue
            indexed += count
            work += max(count, 1)
            if finished:
                job.delete()
            else:
                job.due = now()
                job.save(update_fields=["cursor", "due"])
    return {"indexed": indexed, "failed": failed}
