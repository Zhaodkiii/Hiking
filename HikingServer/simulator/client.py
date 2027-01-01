"""The simulator speaks the mobile HTTP protocol, including signed OSS PUTs."""

import base64
import gzip
import hashlib
import json
from uuid import uuid4

import requests
from rest_framework_simplejwt.tokens import AccessToken


class Rejected(RuntimeError):
    def __init__(self, status, code):
        self.status = status
        super().__init__(f"{status} {code}")


class Mobile:
    def __init__(self, origin):
        self.origin = origin
        self.http = requests.Session()
        self.http.trust_env = False

    def send(self, method, path, body, headers):
        return self.http.request(
            method, self.origin + path, json=body, headers=headers, timeout=(3, 8), allow_redirects=False
        )

    def call(self, actor, method, path, **body):
        headers = {
            "Authorization": "Bearer " + str(AccessToken.for_user(actor.user)),
            "Idempotency-Key": str(uuid4()),
        }
        root = "/api/v1/" if path.startswith("accounts/") else "/api/v1/hiking/"
        response = self.send(method, root + path, body, headers)
        if not 200 <= response.status_code < 300:
            try:
                code = response.json().get("msg", "HTTP")
            except ValueError:
                code = "HTTP"
            raise Rejected(response.status_code, str(code)[:50])
        return response.json()["data"]

    def upload(self, grant, data):
        result = self.http.put(
            grant["url"], headers=grant["headers"], data=data, timeout=(3, 10), allow_redirects=False
        )
        if not 200 <= result.status_code < 300:
            raise Rejected(result.status_code, "OSS")

    def portrait(self, actor):
        from .portrait import portrait

        root = "accounts/me/avatar/"
        profile = self.call(actor, "GET", root)
        if profile["current"] or not profile["can_upload"]:
            return
        data = portrait(actor.pk)
        op = self.call(
            actor,
            "POST",
            root + "uploads/",
            expected_revision=profile["revision"],
            mime="image/jpeg",
            width=512,
            height=512,
            byte_count=len(data),
            sha256=hashlib.sha256(data).hexdigest(),
            md5_base64=base64.b64encode(hashlib.md5(data).digest()).decode(),
        )
        self.upload(op["upload"], data)
        self.call(actor, "POST", root + f"uploads/{op['upload_id']}/complete/", uploaded=True)

    def broadcast(self, walker, session):
        track = {
            "schema_version": 1,
            "activity_id": walker.activity,
            "revision": 1,
            "source": "phone_gps",
            "coordinate_system": "WGS84",
            "segments": [{"id": "segment-0", "start_reason": "start", "points": walker.points}],
        }
        live = []
        ascent = 0
        if hasattr(walker, "events"):
            from .events import archive, elevation_stats, markers, send_crew

            track["segments"] = []
            from itertools import groupby

            for leg, points in groupby(walker.points, key=lambda p: p["leg"]):
                track["segments"].append(
                    {
                        "id": f"segment-{leg}",
                        "start_reason": "start" if not leg else "signal_recovered",
                        "points": [{k: v for k, v in p.items() if k != "leg"} for p in points],
                    }
                )
            live, crew = markers(self, walker)
            send_crew(self, walker, crew)
            ascent = elevation_stats(walker.points).get("ascent_m", 0)
        track["markers"] = live
        files = {
            "track": gzip.compress(json.dumps(track).encode(), mtime=0),
        }
        if getattr(walker, "finished", False):
            archive(self, walker, files["track"])
            return
        payload = {"team_session": session} if walker.kind == "teammate" else {"session": session}
        for kind, data in files.items():
            payload[kind] = {
                "size": len(data),
                "sha": hashlib.sha256(data).hexdigest(),
                "md5": base64.b64encode(hashlib.md5(data).digest()).decode(),
            }
        path = f"activities/{walker.activity}/live/"
        grant = self.call(walker.actor, "POST", path, **payload)
        for kind, item in grant["grants"].items():
            self.upload(item, files[kind])
        stats = {
            "status": "paused" if walker.paused else "recording",
            "distance": walker.metres,
            "seconds": int(walker.elapsed),
            "ascent": ascent,
            "altitude": walker.points[-1].get("altitude_m"),
            "count": len(live),
            "photos": [file for marker in live for file in marker["photos"]],
            "route": walker.trail.title,
        }
        self.call(walker.actor, "POST", path, receipt=grant["receipt"], summary=stats, **payload)


class BackgroundMobile(Mobile):
    """Keep location leases alive even if uploads are slow or OSS is offline."""

    def __init__(self, origin):
        from concurrent.futures import ThreadPoolExecutor

        super().__init__(origin)
        self.pool = ThreadPoolExecutor(max_workers=4)
        self.transfers = {}
        self.failures = {}

    def transfer(self, key, method, *args):
        if key in self.transfers:
            return

        def submit():
            mobile = Mobile(self.origin)
            try:
                method(mobile, *args)
            finally:
                mobile.http.close()

        self.transfers[key] = self.pool.submit(submit)

    def portrait(self, actor):
        self.transfer(("头像", actor.pk), Mobile.portrait, actor)

    def broadcast(self, walker, session):
        from copy import copy

        sample = copy(walker)
        sample.points = walker.points.copy()
        if hasattr(walker, "events"):
            sample.events = walker.events.copy()
        self.transfer(("轨迹", walker.actor.pk), Mobile.broadcast, sample, session)

    def collect(self):
        for key, future in list(self.transfers.items()):
            if future.done():
                del self.transfers[key]
                error = future.exception()
                if error:
                    self.failures[key] = str(error) if isinstance(error, Rejected) else type(error).__name__
                else:
                    self.failures.pop(key, None)
        if self.failures:
            kind, _ = next(iter(self.failures))
            return f" · 上传异常 {len(self.failures)} 项（{kind} {next(iter(self.failures.values()))}）"
        return ""

    def drain(self):
        from concurrent.futures import wait

        for future in self.transfers.values():
            future.cancel()
        wait(self.transfers.values())
        self.transfers.clear()
        self.failures.clear()
