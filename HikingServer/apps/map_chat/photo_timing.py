"""Local opt-in timing. Match the iOS token without logging body, account or signed URL."""
import hashlib
import json
import os
import time
from pathlib import Path
from uuid import UUID

from django.conf import settings


def token(value):
    if not value:
        return ""
    return hashlib.sha256(str(UUID(str(value))).encode()).hexdigest()[:20]


def mark(stage, subject, *, link=None, n=0):
    # A local operator creates run/photo-timing.enabled for a short capture.
    # Diagnostics must never fail a request or a worker job.
    try:
        folder = Path(settings.BASE_DIR) / "run"
        stamp = time.time()
        if not 0 <= stamp - (folder / "photo-timing.enabled").stat().st_mtime < 1800:
            return
        row = dict(ms=time.monotonic_ns() / 1_000_000, utc=stamp, stage=stage,
                   id=token(subject), link=token(link), n=int(n))
        fd = os.open(folder / "photo-timing.jsonl",
                     os.O_APPEND | os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW, 0o600)
        try:
            if os.fstat(fd).st_size < 2_097_152:
                os.write(fd, (json.dumps(row, separators=(",", ":")) + "\n").encode())
        finally:
            os.close(fd)
    except (OSError, ValueError, TypeError, OverflowError):
        pass
