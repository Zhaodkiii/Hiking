"""Opt-in iPhone upload QA. Use a signed iOS build-for-testing, never a real account.

Run python -m scripts.verify_device_upload --device <UDID> --products <Build/Products>.
This runner keeps all identities inside isolated_oss. Only synthetic objects are
sent to the device and only short-lived write grants are in its protected fixture.
"""
import argparse
import base64
import gzip
import hashlib
import json
import plistlib
import re
import subprocess
import tempfile
from io import BytesIO
from pathlib import Path
from time import perf_counter
from uuid import uuid4

from PIL import Image

from scripts.hk31_oss_qa import isolated_oss


def upload(device, products, items):
    (source,) = products.glob("HikingApp_*iphoneos*.xctestrun")
    config = plistlib.loads(source.read_bytes())
    token = str(uuid4()).upper()
    for configuration in config["TestConfigurations"]:
        for target in configuration["TestTargets"]:
            target.setdefault("EnvironmentVariables", {})["HK_DEVICE_FIXTURE"] = token
    with tempfile.TemporaryDirectory() as work, tempfile.NamedTemporaryFile(dir=products, suffix=".xctestrun") as test:
        fixture = Path(work) / f"hk-device-{token}.json"
        fixture.write_text(json.dumps(items))
        plistlib.dump(config, test)
        test.flush()
        subprocess.run(["xcrun", "devicectl", "device", "copy", "to", "--device", device,
                        "--source", str(fixture), "--destination", "Library/Caches/" + fixture.name,
                        "--domain-type", "appDataContainer", "--domain-identifier", "cn.zhaodk.DreamHua"],
                       check=True, stdout=subprocess.DEVNULL, timeout=60)
        command = ["xcodebuild", "test-without-building", "-xctestrun", test.name,
                   "-destination", "platform=iOS,id=" + device, "-parallel-testing-enabled", "NO",
                   "-only-testing:HikingAppTests/DeviceUploadTests/testPhysicalDirectPut"]
        result = subprocess.run(command, check=False, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=230)
        for line in result.stdout.splitlines():
            if "DEVICE_PUT" in line:
                print(line[line.index("DEVICE_PUT"):], flush=True)
            elif "error:" in line or "failed" in line.lower() or "** TEST" in line:
                print(re.sub(r"https?://\S+", "<redacted>", line)[:220], flush=True)
        if result.returncode or result.stdout.count("DEVICE_PUT") != len(items):
            raise RuntimeError("Device test incomplete")


def finish(client, path, grant):
    response = client.post(path + "complete/", {}, format="json")
    assert response.status_code == 200, response.status_code
    return response.json()["data"]


def run(args):
    with isolated_oss() as (client, track):
        from common.oss_direct import worker_bucket
        activity = "b386a446-cfca-49f8-85a3-9c3a3461ce12"
        root = "/api/v1/hiking/uploads/"
        sample = BytesIO()
        Image.effect_noise((1280, 960), 42).convert("RGB").save(sample, "JPEG", quality=82)
        points = [{"seq": i, "lat": 27 + i / 100000, "lon": 114 + i / 100000} for i in range(2000)]
        raw = gzip.compress(json.dumps({
            "schema_version": 1, "activity_id": activity, "revision": 1, "source": "gpx_import",
            "segments": [{"id": "sample", "start_reason": "start", "points": points}],
        }).encode(), mtime=0)
        grants, items = [], []
        for purpose, mime, body in [("activity_photo", "image/jpeg", sample.getvalue()),
                                    ("activity_track", "application/gzip", raw)]:
            fields = {"content_md5": base64.b64encode(hashlib.md5(body).digest()).decode()}
            if purpose == "activity_photo":
                fields.update(width=1280, height=960)
            response = client.post(root, dict(**fields, activity_id=activity, purpose=purpose, mime_type=mime,
                client_file_uuid=str(uuid4()), size_bytes=len(body), sha256=hashlib.sha256(body).hexdigest()), format="json")
            assert response.status_code == 201, response.status_code
            grant = response.json()["data"]
            grants.append((track(grant["url"]), grant))
            items.append({"purpose": purpose, "data": base64.b64encode(body).decode(), "mime": mime,
                              "url": grant["url"], "headers": grant["headers"]})
        upload(args.device, Path(args.products), items)
        for item, (key, grant) in zip(items, grants, strict=True):
            start = perf_counter()
            result = finish(client, root + grant["upload_id"] + "/", grant)
            ms = 1000 * (perf_counter() - start)
            assert result["state"] == "ready" and result["file_id"] == grant["file_id"]
            # Independent QA probe after the timed API, outside app logic.
            storage = worker_bucket()
            assert storage.head_object(key).content_length == len(base64.b64decode(item["data"]))
            assert storage.get_object_acl(key).acl == "private"
            print("DEVICE_CONFIRM", item["purpose"], round(ms, 2), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--device", required=True)
    parser.add_argument("--products", required=True)
    run(parser.parse_args())
