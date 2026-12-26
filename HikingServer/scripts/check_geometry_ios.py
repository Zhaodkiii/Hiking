"""Exercise the simulator's public geometry reader against an isolated Django server."""
import argparse
import os
import plistlib
import subprocess
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch
from wsgiref.simple_server import make_server


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--products", type=Path, required=True)
    parser.add_argument("--device", required=True)
    args = parser.parse_args()
    (bundle,) = args.products.glob("HikingApp*.xctestrun")
    config = plistlib.loads(bundle.read_bytes())
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    os.environ["DJANGO_SETTINGS_MODULE"] = "hiking_server.test_settings"
    from django.conf import settings
    from django.core.management import call_command
    from django.core.wsgi import get_wsgi_application

    db = settings.DATABASES["default"]
    if db["NAME"] != ":memory:" or db["ENGINE"] != "django.db.backends.sqlite3" or settings.HIKING_TEST_GEO_STORE != {}:
        raise RuntimeError("Only an empty in-memory test database and object store are supported")
    settings.ALLOWED_HOSTS = ["127.0.0.1"]
    settings.ALIYUN_ACCESS_KEY_ID = settings.ALIYUN_ACCESS_KEY_SECRET = ""
    app = get_wsgi_application()
    call_command("migrate", run_syncdb=True, verbosity=0, interactive=False)
    call_command("seed_hiking_routes", "--demo", "--with-guide", verbosity=0)

    def application(environ, start_response):
        path = environ["PATH_INFO"]
        if not path.startswith("/objects/"):
            return app(environ, start_response)
        body = settings.HIKING_TEST_GEO_STORE.get(path.removeprefix("/objects/"))
        start_response("200 OK" if body else "404 Not Found", [("Content-Type", "application/geo+json")])
        return [body or b""]

    with make_server("127.0.0.1", 0, application) as server, \
            patch("hiking_routes.publication_files.bucket_for_upload") as signer, \
            patch("hiking_routes.geo_store.load", side_effect=AssertionError("Django resolved geometry")), \
            tempfile.NamedTemporaryFile(dir=args.products, suffix=".xctestrun") as run:
        signer.return_value.sign_url.side_effect = (
            lambda method, key, *a, **kw: "https://fixture.oss-cn-beijing.aliyuncs.com/" + key
        )
        if "TestConfigurations" in config:
            targets = [target for item in config["TestConfigurations"] for target in item["TestTargets"]]
        else:
            targets = [value for key, value in config.items() if not key.startswith("__")]
        for target in targets:
            target.setdefault("EnvironmentVariables", {}).update(
                HK31_LOCAL_PORT=str(server.server_port), HK_P1_MOCK_OSS="1"
            )
        plistlib.dump(config, run)
        run.flush()
        server.timeout = 0.3
        command = ["xcodebuild", "test-without-building", "-xctestrun", run.name,
                   "-destination", "platform=iOS Simulator,id=" + args.device, "-parallel-testing-enabled", "NO",
                   "-only-testing:HikingAppTests/HikingCacheManagementTests/testIsolatedDjangoReader"]
        with subprocess.Popen(command) as proc:
            while proc.poll() is None:
                server.handle_request()
            return proc.returncode


if __name__ == "__main__":
    raise SystemExit(main())
