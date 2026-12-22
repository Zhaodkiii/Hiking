"""Compare HK-31 GET 200/304 over a fresh loopback socket with in-memory data."""

import argparse
import json
import logging
import os
import socket
import sys
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stdout
from io import StringIO
from math import ceil
from pathlib import Path
from socketserver import ThreadingMixIn
from statistics import mean
from threading import Thread
from time import perf_counter_ns
from uuid import uuid4
from wsgiref.simple_server import WSGIServer, make_server

from run_cache_contract import SilentHandler


class LocalServer(ThreadingMixIn, WSGIServer):
    request_queue_size = 32


def setup():
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    os.environ["DJANGO_SETTINGS_MODULE"] = "hiking_server.test_settings"
    os.environ["PYTHON_DOTENV_DISABLED"] = "1"
    import django
    from django.conf import settings
    from django.core.management import call_command
    from django.core.wsgi import get_wsgi_application

    logging.disable(logging.CRITICAL)
    settings.ALLOWED_HOSTS = ["127.0.0.1"]
    settings.DEBUG = False
    settings.ALIYUN_ACCESS_KEY_ID = settings.ALIYUN_ACCESS_KEY_SECRET = ""
    settings.HIKING_CHANGE_CONSUMERS = {}
    settings.CACHES = {
        key: {
            "BACKEND": "django.core.cache.backends.locmem.LocMemCache",
            "LOCATION": key,
        }
        for key in ("default", "map_chat")
    }
    settings.DATABASES = {
        "default": {
            "ENGINE": "django.db.backends.sqlite3",
            "NAME": f"file:hk31-{uuid4().hex}?mode=memory&cache=shared",
        }
    }
    django.setup()
    with redirect_stdout(StringIO()):
        call_command("migrate", run_syncdb=True, verbosity=0, interactive=False)
        call_command("seed_hiking_routes", "--demo")
    return get_wsgi_application()


def measure(port, path, tag=None):
    conditional = f"If-None-Match: {tag}\r\n" if tag else ""
    request = (
        f"GET {path} HTTP/1.0\r\nHost: 127.0.0.1\r\n"
        f"Accept: application/json\r\n{conditional}\r\n"
    ).encode("ascii")
    start = perf_counter_ns()
    response = bytearray()
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=5) as sock:
            sock.sendall(request)
            while chunk := sock.recv(65536):
                response.extend(chunk)
        elapsed = (perf_counter_ns() - start) / 1e6
        head, body = bytes(response).split(b"\r\n\r\n", 1)
        lines = head.decode("latin1").split("\r\n")
        headers = {
            k.lower(): v.strip() for k, v in (line.split(":", 1) for line in lines[1:])
        }
        # Exclude the instrumentation-only counter header from response sizes.
        sql = headers["x-bench-queries"]
        size = len(response) - len(f"X-Bench-Queries: {sql}\r\n")
        return (
            elapsed,
            size,
            int(sql),
            int(lines[0].split()[1]),
            headers,
            body,
            len(request),
        )
    except (OSError, KeyError, ValueError, IndexError):
        return (
            (perf_counter_ns() - start) / 1e6,
            len(response),
            0,
            0,
            {},
            b"",
            len(request),
        )


def run(server, paths, samples, workers):
    from django.test import override_settings

    port = server.server_port
    results = []
    for label, path in paths.items():
        _, _, _, status, headers, body, _ = measure(port, path)
        if status != 200 or not headers.get("etag") or json.loads(body)["code"] != 0:
            raise RuntimeError(f"{label} fixture failed, status={status}")
        tag = headers["etag"]
        for mode in ("disabled", "200", "304"):
            overrides = (
                {"HIKING_CACHE_PROJECTIONS": frozenset()} if mode == "disabled" else {}
            )

            # Wait for every worker between switches.
            def hit(_, path=path, mode=mode, tag=tag):
                return measure(port, path, tag if mode == "304" else None)

            with override_settings(**overrides), ThreadPoolExecutor(workers) as pool:
                if mode == "disabled":
                    rollback = measure(port, path, tag)
                    if (
                        rollback[3] != 200
                        or rollback[5] != body
                        or "etag" in rollback[4]
                        or "no-store" not in rollback[4].get("cache-control", "")
                    ):
                        raise RuntimeError(
                            f"{label} rollback failed with an old validator"
                        )
                list(pool.map(hit, range(workers * 2)))
                rows = list(pool.map(hit, range(samples)))
            errors = 0
            for _, _, _, code, h, payload, _ in rows:
                if mode == "disabled":
                    valid = (
                        code == 200
                        and payload == body
                        and "etag" not in h
                        and "no-store" in h.get("cache-control", "")
                    )
                elif mode == "304":
                    valid = code == 304 and not payload and h.get("etag") == tag
                else:
                    valid = code == 200 and payload == body and h.get("etag") == tag
                errors += not valid
            times = sorted(r[0] for r in rows)
            results.append(
                {
                    "route": label,
                    "mode": mode,
                    "n": samples,
                    "errors": errors,
                    "statuses": dict(Counter(r[3] for r in rows)),
                    "p50_ms": round(times[ceil(samples * 0.5) - 1], 2),
                    "p95_ms": round(times[ceil(samples * 0.95) - 1], 2),
                    "avg_request_bytes": round(mean(r[6] for r in rows), 1),
                    "avg_response_bytes": round(mean(r[1] for r in rows), 1),
                    "avg_body_bytes": round(mean(len(r[5]) for r in rows), 1),
                    "avg_sql": round(mean(r[2] for r in rows), 2),
                }
            )
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--samples", type=int, default=100)
    parser.add_argument("--workers", type=int, choices=range(1, 17), default=4)
    args = parser.parse_args()
    if not 1 <= args.samples <= 10000:
        parser.error("--samples must be 1..10000")
    handler = setup()
    from django.db import connection

    from hiking_routes.services import published_routes

    version = published_routes().first().published_version.uuid
    base = "/api/v1/hiking/"
    paths = {key: base + key + "/" for key in ("regions", "destinations", "routes")}
    paths["detail"] = base + f"route-versions/{version}/"

    def application(environ, start_response):
        if (
            environ["REQUEST_METHOD"] != "GET"
            or environ["PATH_INFO"] not in paths.values()
        ):
            start_response("404 Not Found", [("Content-Length", "0")])
            return [b""]
        count = 0

        def tally(execute, sql, params, many, context):
            nonlocal count
            count += 1
            return execute(sql, params, many, context)

        def report(status, headers, exc_info=None):
            return start_response(
                status, headers + [("X-Bench-Queries", str(count))], exc_info
            )

        with connection.execute_wrapper(tally):
            return handler(environ, report)

    with make_server(
        "127.0.0.1",
        0,
        application,
        server_class=LocalServer,
        handler_class=SilentHandler,
    ) as server:
        worker = Thread(target=server.serve_forever)
        worker.start()
        try:
            results = run(server, paths, args.samples, args.workers)
        finally:
            server.shutdown()
            worker.join()
    print(
        json.dumps(
            {"port": server.server_port, "workers": args.workers, "results": results},
            indent=2,
        )
    )
    if any(row["errors"] for row in results):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
