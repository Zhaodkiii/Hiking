"""Physical iOS GPX and OSS test with an isolated in-memory Django database.

Run as python -m scripts.verify_device_route --device UDID --products Build/Products.
USB exchanges the disposable publication metadata and one-use grants. The app
never sends the original track or generated files through the Mac. Timers exclude
XCTest startup, USB coordination, and independent post-publication probes.
"""
import argparse
import json
import plistlib
import subprocess
import tempfile
from pathlib import Path
from time import monotonic, sleep
from uuid import UUID, uuid4

from scripts.hk31_oss_qa import isolated_oss


def copy(device, direction, source, destination):
    return subprocess.run(
        ["xcrun", "devicectl", "device", "copy", direction, "--device", device,
         "--domain-type", "appDataContainer", "--domain-identifier", "cn.zhaodk.DreamHua",
         "--source", str(source), "--destination", str(destination)],
        timeout=15, check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    ).returncode == 0


def send_grants(client, track, device, root, name):
    package = json.loads((root / "request").read_bytes())
    data, files = package["route"], package["files"]
    assert len(files) == 3 and len(data["segments"]) == 2
    from hiking_routes.models import Destination
    Destination.objects.create(uuid=UUID(data["destination_id"]), name="测试公园", region_code="340104",
                               center_lon=117.149, center_lat=31.846, status="published", revision=1)
    req = {"route_id": data["route_id"], "version_id": data["version_id"], "files": files}
    start = monotonic()
    response = client.post("/api/v1/hiking/route-file-uploads/", req, format="json")
    assert response.status_code == 201, response.status_code
    grants = response.json()["data"]["items"]
    print("DEVICE_ROUTE_GRANT_MS", round(1000 * (monotonic() - start), 2), flush=True)
    sizes = {item["file_id"]: item["size"] for item in files}
    objects = [(track(g["url"]), sizes[g["file_id"]]) for g in grants]
    data["files"] = [item.pop("token") for item in grants]
    (root / "response").write_text(json.dumps(grants))
    if not copy(device, "to", root / "response", name + ".response"):
        raise RuntimeError("Could not transfer QA grants")
    return data, package["key"], objects


def run(device, products):
    (source,) = products.glob("HikingApp_*iphoneos*.xctestrun")
    config = plistlib.loads(source.read_bytes())
    nonce = str(uuid4()).upper()
    name = "Library/Caches/hk-route-" + nonce
    for configuration in config["TestConfigurations"]:
        for target in configuration["TestTargets"]:
            target.setdefault("EnvironmentVariables", {})["HK_ROUTE_USB"] = nonce
    with isolated_oss() as (client, track), tempfile.TemporaryDirectory() as work, \
            tempfile.NamedTemporaryFile(dir=products, suffix=".xctestrun") as test:
        from django.urls import get_resolver

        from common.oss_direct import worker_bucket

        # APIClient bypasses our ASGI/WSGI startup. Measure that cost separately.
        init = monotonic()
        _ = get_resolver().url_patterns
        print("DEVICE_ROUTE_URL_INIT_MS", round((monotonic() - init) * 1000, 2), flush=True)
        root = Path(work)
        plistlib.dump(config, test)
        test.flush()
        command = ["xcodebuild", "test-without-building", "-xctestrun", test.name,
                   "-destination", "platform=iOS,id=" + device, "-parallel-testing-enabled", "NO",
                   "-only-testing:HikingAppTests/HikingRoutePublicationEndToEndTests/testOfflineGPXToPublicPackageTiming",
                   "-only-testing:HikingAppTests/ChatStoreTests/testPhotoRetryReusesConfirmedPartAndSubmitsOneIntent"]
        with (root / "xcode").open("w") as log, subprocess.Popen(
                command, stdout=log, stderr=subprocess.STDOUT) as child:
            try:
                deadline = monotonic() + 150
                while child.poll() is None and monotonic() < deadline:
                    sleep(1)
                    if copy(device, "from", name + ".request", root / "request"):
                        data, key, objects = send_grants(client, track, device, root, name)
                        break
                else:
                    raise RuntimeError("No GPX metadata from physical test")
                child.wait(timeout=110)
            finally:
                if child.poll() is None:
                    child.terminate()
                output = (root / "xcode").read_text()
                for line in output.splitlines():
                    if line.startswith(("HK32_ROUTE_OFFLINE", "DEVICE_ROUTE_UPLOAD", "** TEST")):
                        print(line, flush=True)
                    elif "error:" in line or "failed" in line:
                        print(line.partition("https:")[0][:200], flush=True)
        if child.returncode or "DEVICE_ROUTE_UPLOAD" not in output:
            raise RuntimeError("Incomplete device upload")
        url = "/api/v1/hiking/route-publications/"
        start = monotonic()
        published = client.post(url, data, format="json", HTTP_IDEMPOTENCY_KEY=key)
        assert published.status_code == 200, published.status_code
        assert published.json()["data"]["version_id"] == data["version_id"]
        print("DEVICE_ROUTE_PUBLISH_MS", round(1000 * (monotonic() - start), 2), flush=True)
        replay = client.post(url, data, format="json", HTTP_IDEMPOTENCY_KEY=key)
        assert replay.json()["data"]["version_id"] == data["version_id"]
        bucket = worker_bucket()
        for obj, size in objects:
            assert bucket.head_object(obj).content_length == size
            assert bucket.get_object_acl(obj).acl == "private"
        print("DEVICE_ROUTE_VERIFIED", len(objects), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True)
    parser.add_argument("--products", type=Path, required=True)
    args = parser.parse_args()
    run(args.device, args.products)
