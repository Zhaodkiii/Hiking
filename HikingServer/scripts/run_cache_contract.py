"""Run an isolated, loopback-only HK-31 integration fixture with no external storage."""

import argparse
import os
import re
import sys
from pathlib import Path
from wsgiref.simple_server import WSGIRequestHandler, make_server


class SilentHandler(WSGIRequestHandler):
    def log_message(self, *args):
        # Do not log signed cursors or queries.
        pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=28331)
    args = parser.parse_args()
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    os.environ["DJANGO_SETTINGS_MODULE"] = "hiking_server.test_settings"
    import django
    from django.conf import settings
    from django.core.management import call_command
    from django.core.wsgi import get_wsgi_application

    settings.ALLOWED_HOSTS = ["localhost", "127.0.0.1"]
    settings.ALIYUN_ACCESS_KEY_ID = settings.ALIYUN_ACCESS_KEY_SECRET = ""
    settings.DEBUG = False
    db = settings.DATABASES["default"]
    if db["NAME"] != ":memory:" or db["ENGINE"] != "django.db.backends.sqlite3":
        raise RuntimeError("Only isolated SQLite is supported")
    django.setup()
    call_command("migrate", run_syncdb=True, verbosity=0, interactive=False)
    call_command("seed_hiking_routes", "--demo")
    handler = get_wsgi_application()

    def application(environ, start_response):
        path = environ["PATH_INFO"]
        readable = path in {
            "/api/v1/hiking/regions/",
            "/api/v1/hiking/destinations/",
            "/api/v1/hiking/routes/",
            "/api/v1/hiking/resource-changes/",
        } or re.fullmatch(r"/api/v1/hiking/route-versions/[a-fA-F0-9-]{36}/", path)
        reconcile = (
            path == "/api/v1/hiking/resource-changes/"
            and environ["REQUEST_METHOD"] == "POST"
        )
        if not (readable and environ["REQUEST_METHOD"] in {"GET", "HEAD"} or reconcile):
            start_response("404 Not Found", [("Content-Length", "0")])
            return [b""]
        return handler(environ, start_response)

    with make_server(
        "127.0.0.1", args.port, application, handler_class=SilentHandler
    ) as http:
        print(
            f"HK-31 test fixture http://127.0.0.1:{http.server_port}/api/v1/hiking/",
            flush=True,
        )
        http.serve_forever()


if __name__ == "__main__":
    main()
