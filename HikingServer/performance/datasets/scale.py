"""Exercise the actual Django views against a private, disposable MySQL socket."""

import json
import os
import re
import statistics
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
os.environ["DJANGO_SETTINGS_MODULE"] = "hiking_server.settings.testing"
import django
from django.conf import settings

socket = os.environ["PERF_SOCKET"]
if not re.fullmatch(r"/tmp/hike-perf\.\w{8}/mysql.sock", socket):
    raise SystemExit("Use datasets/mysql.sh")
settings.DATABASES = {
    "default": {
        "ENGINE": "django.db.backends.mysql",
        "NAME": "hike_perf",
        "USER": "root",
        "HOST": socket,
    }
}
settings.ALLOWED_HOSTS = ["testserver"]
settings.CACHES = {
    k: {"BACKEND": "django.core.cache.backends.locmem.LocMemCache"}
    for k in settings.CACHES
}
django.setup()
from django.core.management import call_command
from django.db import connection
from django.test import Client
from django.test.utils import CaptureQueriesContext
from hiking_routes.map_window import _overviews
from hiking_routes.models import Destination, Route, RouteVersion, TrackIndex

cur = connection.cursor()
if "hiking_route" not in connection.introspection.table_names():
    call_command("migrate", run_syncdb=True, verbosity=0)
    call_command("seed_hiking_routes", "--demo", verbosity=0)
r = Route.objects.get(seed_key="demo-loop")
v = r.published_version
d = r.destination
track, _ = TrackIndex.objects.get_or_create(
    version=v, defaults={"revision": 1, "source_hash": "fixture"}
)
print("templates", r.pk, v.pk, d.pk, track.pk, flush=True)
cur.execute("CREATE TEMPORARY TABLE nums (n INT PRIMARY KEY)")
cur.executemany("INSERT INTO nums VALUES (%s)", [(i,) for i in range(1000)])
cur.execute("CREATE TEMPORARY TABLE nums2 AS SELECT * FROM nums")


def clone(obj, expr, count):
    table = obj._meta.db_table
    fields = [f.column for f in obj._meta.concrete_fields]
    cols = ",".join(f"`{k}`" for k in fields)
    select = ",".join(expr.get(k, f"s.`{k}`") for k in fields)
    cur.execute(
        f"INSERT INTO {table} ({cols}) SELECT {select} FROM {table} s JOIN "
        f"(SELECT a.n+1000*b.n AS i FROM nums a JOIN nums2 b ON b.n<{(count+999)//1000}) seq "
        f"ON i<{count} WHERE s.id={obj.pk}"
    )


client = Client()
queries = {
    "overview": "map-window/?west=-180000&east=180000&south=-90000&north=90000",
    "window": "map-window/?west=120300&east=120650&south=31200&north=31400",
    "empty": "map-window/?west=10000&east=10500&south=32000&north=32500",
    "search": "routes/?q=苏州&limit=20",
}
previous = Route.objects.filter(id__gte=1000).count()
for size in (10000, 50000, 100000):
    if previous > size:
        continue
    if size > previous:
        base = str(1000 + previous)
        common = {"id": base + "+i", "uuid": "replace(uuid(),'-','')"}
        place = str(1000 + previous // 5) + "+floor(i/5)"

        # 10% of starts in a popular area, others distributed across a continental box.
        def coord(n, hot, low, span, salt):
            return f"if(mod({n},10)=0,{hot}+mod(({n})*{salt},1009)/10090,{low}+mod(({n})*{salt},1009)*{span}/1009)"

        def xy(n):
            return coord(n, 120.4, 78, 52, 317), coord(n, 31.25, 20, 30, 419)

        x, y = xy("i")
        clone(
            d,
            {
                "id": str(1000 + previous // 5) + "+i",
                "uuid": common["uuid"],
                "name": "concat('地点',i)",
                "seed_key": "NULL",
                "center_lon": x,
                "center_lat": y,
            },
            (size - previous) // 5,
        )
        count = size - previous
        clone(
            r,
            dict(
                **common,
                seed_key="NULL",
                destination_id=place,
                published_version_id="NULL",
            ),
            count,
        )
        clone(
            v,
            dict(
                **common,
                route_id=common["id"],
                primary_destination_id=place,
                title="if(mod(floor(i/5),10)=0,concat('苏州',i),concat('线路',i))",
            ),
            count,
        )
        x, y = xy("floor(i/5)")
        clone(
            track,
            {
                "id": common["id"],
                "version_id": common["id"],
                "start_lon": x,
                "start_lat": y,
            },
            count,
        )
        cur.execute(f"UPDATE hiking_route SET published_version_id=id WHERE id>={base}")
        for model in (Route, RouteVersion, Destination, TrackIndex):
            cur.execute("ANALYZE TABLE " + model._meta.db_table)
            cur.fetchall()
        previous = size
    _overviews.clear()  # bulk SQL bypasses publication signals
    for name, path in queries.items():
        times = []
        for run in range(4):
            with CaptureQueriesContext(connection) as sql:
                start = time.perf_counter()
                res = client.get("/api/v1/hiking/" + path)
                ms = (time.perf_counter() - start) * 1000
            assert res.status_code == 200, res.content[:100]
            data = res.json()["data"]
            num = (
                sum(b["routes"] for b in data.get("clusters", []))
                if name == "overview"
                else len(data["items"])
            )
            assert (
                num >= size
                if name == "overview"
                else num == (0 if name == "empty" else 20)
            ), num
            if run:
                times.append(round(ms, 1))
            else:
                cold = round(ms, 1)
        slow = max(sql.captured_queries, key=lambda q: float(q["time"]))
        cur.execute("EXPLAIN " + slow["sql"])
        plan = [
            dict(zip([c[0] for c in cur.description], row)) for row in cur.fetchall()
        ]
        print(
            json.dumps(
                {
                    "size": size,
                    "endpoint": name,
                    "cold_ms": cold,
                    "ms": times,
                    "median": statistics.median(times),
                    "rows": num,
                    "queries": len(sql),
                    "bytes": len(res.content),
                    "plan": [
                        [p["table"], p["type"], p["key"], p["rows"]] for p in plan
                    ],
                }
            )
        )

if "--http" in sys.argv:
    # Bind a new ephemeral loopback endpoint. Never forward to the user's dev service.
    import subprocess
    import threading
    from socketserver import ThreadingMixIn
    from wsgiref.simple_server import WSGIRequestHandler, WSGIServer, make_server

    from django.core.wsgi import get_wsgi_application

    class Server(ThreadingMixIn, WSGIServer):
        request_queue_size = 64

    class Quiet(WSGIRequestHandler):
        def log_message(self, *args):
            pass

    settings.ALLOWED_HOSTS = ["127.0.0.1"]
    settings.DEBUG = False
    with make_server("127.0.0.1", 0, get_wsgi_application(), Server, Quiet) as server:
        results = (
            Path(__file__).resolve().parents[1]
            / "reports"
            / time.strftime("fixture-%Y%m%d-%H%M%S")
        )
        results.mkdir(exist_ok=False)
        runner = threading.Thread(target=server.serve_forever, daemon=True)
        runner.start()
        try:
            for users in (1, 5, 10, 20, 30):
                result = subprocess.run(
                    [
                        "k6",
                        "run",
                        "--no-usage-report",
                        "-q",
                        "-e",
                        "TARGET=fixture",
                        "-e",
                        "FIXTURE_PORT=" + str(server.server_port),
                        "-e",
                        "FIXTURE_VUS=" + str(users),
                        "--summary-export",
                        str(results / f"fixture-{users}.json"),
                        "tests/fixture.js",
                    ],
                    check=False,
                    cwd=Path(__file__).resolve().parents[1],
                    env={
                        k: v for k, v in os.environ.items() if not k.startswith("K6_")
                    },
                )
                if result.returncode:
                    raise SystemExit(result.returncode)
        finally:
            server.shutdown()
            runner.join()
