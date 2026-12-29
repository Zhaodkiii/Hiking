"""Run on a trusted operator machine. No Google credentials or user data required."""

import argparse
import json
import os
import re
import sys
import tempfile
import time
from datetime import UTC, datetime
from email.utils import parsedate_to_datetime
from pathlib import Path

import httpx

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT), str(ROOT / "apps")]
from accounts.auth.google_keys import parse_keys

URL = "https://www.googleapis.com/oauth2/v3/certs"


def snapshot(response, now):
    response.raise_for_status()
    policy = response.headers["cache-control"].lower()
    ttl = re.search(r"(?:^|,)\s*max-age=(\d+)", policy)
    if not ttl or "no-store" in policy or "no-cache" in policy:
        raise ValueError("Missing cache lifetime")
    issued = parsedate_to_datetime(response.headers["date"]).timestamp()
    age = max(0, now - issued, int(response.headers.get("age", 0)))
    expiry = int(now + min(int(ttl[1]) - age, 86400))
    if expiry <= now or issued > now + 60:
        raise ValueError("Stale JWKS or incorrect system time")
    data = {"keys": response.json()["keys"], "fetched_at": now, "expires_at": expiry}
    parse_keys(data)
    return data


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--stdout", action="store_true", help="Stream to trusted SSH installer"
    )
    args = parser.parse_args()
    response = httpx.get(URL, timeout=15, follow_redirects=False)
    data = snapshot(response, int(time.time()))
    encoded = json.dumps(data)
    if args.stdout:
        print(encoded)
    else:
        target = ROOT / ".runtime/google/jwks.json"
        target.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(
            dir=target.parent, mode="w", delete=False
        ) as handle:
            handle.write(encoded)
        os.replace(handle.name, target)
    print(
        "Google JWKS valid until",
        datetime.fromtimestamp(data["expires_at"], UTC),
        file=sys.stderr,
    )


if __name__ == "__main__":
    main()
