"""Exercise real macOS Apache proxying to a disposable local Django instance only."""

import gzip
import http.client
import json
import socket
import subprocess
import tempfile
import threading
import time
from pathlib import Path
from wsgiref.simple_server import make_server

from benchmark_cache_contract import setup
from run_cache_contract import SilentHandler

LOCAL = "127.0.0.1"


def read(port, path, headers):
    conn = http.client.HTTPConnection(LOCAL, port, timeout=4)
    try:
        conn.request("GET", path, headers=headers)
        answer = conn.getresponse()
        data = answer.read()
        if answer.getheader("Content-Encoding") == "gzip":
            data = gzip.decompress(data)
        return answer, data
    finally:
        conn.close()


def verify(proxy, origin):
    from hiking_routes.models import Route

    path = "/api/v1/hiking/routes/"
    public = {"Accept-Encoding": "gzip", "Accept-Language": "zh-Hans"}
    source, source_bytes = read(origin, path, public)
    r, body = read(proxy, path, public)
    assert source.status == r.status == 200 and source_bytes == body
    assert r.getheader("ETag") == source.getheader("ETag")
    assert r.getheader("Content-Encoding") == "gzip"
    assert r.getheader("Age") is None
    tag = r.getheader("ETag")
    condition = {**public, "If-None-Match": tag}
    unchanged, empty = read(proxy, path, condition)
    assert unchanged.status == 304 and not empty
    assert unchanged.getheader("ETag") == tag
    assert unchanged.getheader("Cache-Control") == r.getheader("Cache-Control")
    for changed in ({"Accept-Language": "en"}, {"Accept-Encoding": "identity"}):
        variant, _ = read(proxy, path, {**condition, **changed})
        assert variant.status == 200 and variant.getheader("ETag") != tag
    for changed in ({"Cookie": "auth=demo"}, {"Authorization": "Bearer invalid"}):
        private, _ = read(proxy, path, {**condition, **changed})
        assert private.status == 200 and not private.getheader("ETag")
        assert "no-store" in private.getheader("Cache-Control")
    item = json.loads(body)["data"]["items"][0]
    route = Route.objects.get(uuid=item["id"])
    url = path + item["id"] + "/"
    before, _ = read(proxy, url, public)
    route.status = "withdrawn"
    route.save()
    for port in (origin, proxy):
        after, _ = read(
            port, url, {**public, "If-None-Match": before.getheader("ETag")}
        )
        assert after.status == 404 and not after.getheader("ETag")
    print(
        "PASS: gzip, 304 empty, Vary, Cookie and Authorization bypass, Age absent, withdrawal 404 at origin and proxy"
    )


def main():
    app = setup()
    with (
        tempfile.TemporaryDirectory() as tmp,
        make_server(LOCAL, 0, app, handler_class=SilentHandler) as origin,
    ):
        with socket.socket() as probe:
            probe.bind((LOCAL, 0))
            port = probe.getsockname()[1]
        root = Path(tmp).resolve()
        config = root / "proxy.conf"
        modules = (
            "mpm_prefork",
            "unixd",
            "authz_core",
            "proxy",
            "proxy_http",
            "filter",
            "deflate",
        )
        lines = [
            f"LoadModule {m}_module /usr/libexec/apache2/mod_{m}.so" for m in modules
        ]
        config.write_text(
            "\n".join(lines)
            + f"""
ServerRoot "{root}"
DefaultRuntimeDir "{root}"
ServerName localhost
PidFile "{root}/httpd.pid"
ErrorLog "{root}/error.log"
Listen {LOCAL}:{port}
DocumentRoot "{root}"
ProxyRequests Off
DeflateAlterETag NoChange
ProxyPass /api/ http://{LOCAL}:{origin.server_port}/api/
<Location "/">
    Require all denied
</Location>
<Location "/api/">
    Require all granted
    SetOutputFilter DEFLATE
</Location>
"""
        )
        t = threading.Thread(target=origin.serve_forever, daemon=True)
        t.start()
        child = subprocess.Popen(["/usr/sbin/httpd", "-X", "-f", str(config)])
        try:
            for _ in range(80):
                if child.poll() is not None:
                    raise RuntimeError((root / "error.log").read_text())
                try:
                    with socket.create_connection((LOCAL, port), timeout=0.2):
                        break
                except OSError:
                    time.sleep(0.05)
            verify(port, origin.server_port)
        finally:
            child.terminate()
            child.wait(timeout=5)
            origin.shutdown()
            t.join(timeout=2)


if __name__ == "__main__":
    main()
