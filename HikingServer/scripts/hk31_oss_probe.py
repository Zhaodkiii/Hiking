"""Read-only HK31 OSS check. No upload, listing, deletion or user-object access.

Uses a random key which is guaranteed not to be an application object. Only
status codes and aggregate configuration checks go to stdout. Even an unexpected
200 closes the stream immediately without downloading a body.
"""
import json
import logging
import os
import re
import time
from pathlib import Path
from urllib.parse import urlsplit
from uuid import uuid4

import oss2
import requests
from dotenv import dotenv_values


def run():
    env = {**dotenv_values(Path(__file__).resolve().parents[1] / ".env"), **os.environ}
    endpoint = env["ALIYUN_OSS_ENDPOINT"]
    region = env["ALIYUN_OSS_REGION"]
    bucket_name = env["ALIYUN_OSS_BUCKET"]
    if not re.fullmatch(r"https://oss-" + re.escape(region) + r"\.aliyuncs\.com/?", endpoint):
        raise ValueError("Unexpected endpoint")
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]{1,61}[a-z0-9]", bucket_name):
        raise ValueError("Unexpected bucket")
    auth = oss2.AuthV4(env["ALIYUN_ACCESS_KEY_ID"], env["ALIYUN_ACCESS_KEY_SECRET"])
    bucket = oss2.Bucket(auth, endpoint, bucket_name, region=region, connect_timeout=10)
    host = bucket_name + "." + urlsplit(endpoint).hostname
    key = "hiking/dev/tests/hk31/absent-" + uuid4().hex
    result = {}
    try:
        result["bucket_private"] = bucket.get_bucket_acl().acl == "private"
    except oss2.exceptions.OssError:
        result["bucket_private"] = None
    try:
        result["custom_domain_count"] = len(bucket.list_bucket_cname().cname)
    except oss2.exceptions.OssError:
        result["custom_domain_count"] = None

    with requests.Session() as session:
        session.trust_env = False

        def probe(url):
            parsed = urlsplit(url)
            if parsed.scheme != "https" or parsed.netloc != host or parsed.path != "/" + key:
                raise ValueError("Unexpected destination")
            with session.get(url, stream=True, allow_redirects=False, timeout=10) as response:
                return response.status_code

        fresh = bucket.sign_url("GET", key, 60, slash_safe=True)
        result["signed_missing"] = probe(fresh)
        result["unsigned_missing"] = probe(fresh.split("?")[0])
        expired = bucket.sign_url("GET", key, 2, slash_safe=True)
        time.sleep(4)
        result["expired_missing"] = probe(expired)
        result["reissued_missing"] = probe(bucket.sign_url("GET", key, 60, slash_safe=True))
    print(json.dumps(result, sort_keys=True))
    return (result["signed_missing"], result["expired_missing"], result["reissued_missing"]) == (404, 403, 404)


if __name__ == "__main__":
    logging.disable(logging.CRITICAL)
    try:
        success = run()
    except Exception as exc:  # noqa: BLE001 - SDK and transport messages may contain signed URLs
        print(json.dumps({"probe_error": type(exc).__name__}))
        success = False
    raise SystemExit(0 if success else 1)
