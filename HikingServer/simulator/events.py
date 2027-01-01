"""Progress-triggered private trail journal, using the mobile upload and snapshot protocol."""

import base64
import hashlib
from datetime import datetime
from io import BytesIO
from pathlib import Path
from uuid import UUID, uuid5

from django.conf import settings
from PIL import Image

# One actor per milestone. Smaller groups share the assignments.
STOPS = [
    (0.10, 0, "出发留影", "沿着山脊出发", True),
    (0.25, 3, "岔路口", "注意核对线路方向", False),
    (0.35, 2, "沿途风景", "在这里拍一张", True),
    (0.45, 4, "休息点", "稍作休整，等一等后面的队友", False),
    (0.55, 1, "补给点", "停下来补充饮水", False),
    (0.76, 2, "队伍集合", "队友已经跟上", False),
    (0.90, 0, "山顶打卡", "快到终点了", True),
]


def ident(w, label):
    return str(uuid5(UUID(w.activity), label))


def stamp(point):
    return datetime.fromisoformat(point["time"]).timestamp()


def upload(api, w, client_id, data, photo=None):
    fields = {"purpose": "activity_track", "mime_type": "application/gzip"}
    if photo:
        fields.update(
            purpose="activity_photo",
            mime_type="image/jpeg",
            width=photo[0],
            height=photo[1],
        )
    grant = api.call(
        w.actor,
        "POST",
        "uploads/",
        activity_id=w.activity,
        client_file_uuid=client_id,
        size_bytes=len(data),
        sha256=hashlib.sha256(data).hexdigest(),
        content_md5=base64.b64encode(hashlib.md5(data).digest()).decode(),
        **fields,
    )
    if grant["state"] != "ready":
        try:
            api.upload(grant, data)
        except RuntimeError as exc:
            if getattr(exc, "status", None) != 409:
                raise
        grant = api.call(w.actor, "POST", f"uploads/{grant['upload_id']}/complete/")
    return grant["file_id"]


def markers(api, w):
    live, crew = [], []
    for event in w.events:
        uid = event["id"]
        photo = event["photo"]
        if photo and uid not in w.uploaded:
            folder = Path(settings.BASE_DIR) / "simulator" / "photos"
            files = sorted(folder.glob("*.jpg"))
            if not files:
                files = [
                    Path(settings.BASE_DIR).parent
                    / "HikingApp/HikingAppClient/App/Resources/Assets.xcassets/HikingHomeHero.imageset/ridge.jpg"
                ]
            file = files[[0, 2, 6].index(event["index"]) % len(files)]
            data = file.read_bytes()
            with Image.open(BytesIO(data)) as source:
                size = source.size
            w.uploaded[uid] = upload(api, w, photo, data, size)
        point = {k: event[k] for k in ("lat", "lon", "title")}
        live.append(
            dict(
                point,
                id=uid,
                time=stamp(event),
                note=event["note"],
                photos=[w.uploaded[uid]] if photo else [],
            )
        )
        crew.append(dict(point, time=stamp(event), group=False, photos=[photo] if photo else []))
    return live, crew


def send_crew(api, w, crew):
    cursor = w.crew_cursor.get("last", 0)
    result = api.call(
        w.actor,
        "POST",
        f"activities/{w.activity}/crew/",
        plan=w.team["id"],
        grant=ident(w, "crew"),
        look=w.look,
        finished=w.finished,
        markers=crew,
        points=[[stamp(p), p["lat"], p["lon"], p.get("altitude_m", 0), p["leg"]] for p in w.points if stamp(p) > cursor],
    )
    w.crew_cursor["last"] = result["last"]


def elevation_stats(points):
    up = down = 0.0
    previous = None
    for point in points:
        altitude = point.get("altitude_m")
        if altitude is not None and previous is not None and point["leg"] == previous["leg"]:
            delta = altitude - previous["altitude_m"]
            up += max(delta, 0)
            down += max(-delta, 0)
        previous = point if altitude is not None else None
    return {"ascent_m": up, "descent_m": down} if any("altitude_m" in p for p in points) else {}


def archive(api, w, data):
    track = upload(api, w, ident(w, "track"), data)
    snapshot = ident(w, "snapshot")
    points, attachments = [], []
    for i, event in enumerate(w.events):
        uid = event["id"]
        points.append(
            {
                "waypoint_id": uid,
                "category": "junction" if event["title"] == "岔路口" else "note",
                "geometry_kind": "point",
                "name": event["title"],
                "description": event["note"],
                "lon": event["lon"],
                "lat": event["lat"],
                "location_source": "recorded",
                "observed_at": event["time"],
                "sequence": i,
            }
        )
        if event["photo"]:
            attachments.append(
                {
                    "attachment_id": event["photo"],
                    "file_id": w.uploaded[uid],
                    "role": "waypoint_photo",
                    "waypoint_id": uid,
                    "captured_at": event["time"],
                }
            )
    duration = max(0, stamp(w.points[-1]) - stamp(w.points[0]))
    start = w.points[0]["time"]
    api.call(
        w.actor,
        "PUT",
        f"activities/{w.activity}/snapshots/{snapshot}/",
        shell={
            "started_at": start,
            "activity_type": "hiking",
            "plan_uuid": w.team["id"],
            "reference_version_id": w.version,
        },
        revision={
            "snapshot_id": snapshot,
            "base_revision": 0,
            "status": "finished",
            "started_at": start,
            "ended_at": w.points[-1]["time"],
            "active_s": duration,
            "elapsed_s": duration,
            "distance_m": w.metres,
            **elevation_stats(w.points),
            "stats_algorithm_version": "1",
            "track_file_id": track,
            "waypoint_ids": [m["waypoint_id"] for m in points],
            "attachment_ids": [m["attachment_id"] for m in attachments],
        },
        waypoints=points,
        attachments=attachments,
    )
    api.call(
        w.actor,
        "POST",
        f"map-chat/plan-live/{w.team['id']}/",
        action="finish_activity",
        activity_id=w.activity,
    )
    w.uploaded["finished"] = True
