import json
import os
import tempfile
from pathlib import Path
from unittest.mock import patch
from uuid import uuid4

from django.test import SimpleTestCase

from .photo_timing import mark, token


class PhotoTimingTests(SimpleTestCase):
    def test_capture_requires_fresh_marker_and_omits_raw_identifiers(self):
        with tempfile.TemporaryDirectory() as base, self.settings(BASE_DIR=base):
            folder = Path(base, "run")
            folder.mkdir()
            marker = folder / "photo-timing.enabled"
            log = folder / "photo-timing.jsonl"
            key, peer = uuid4(), uuid4()
            mark("disabled", key)
            self.assertFalse(log.exists())
            marker.touch()
            mark("published", str(key).upper(), link=peer, n=1)
            self.assertEqual(log.stat().st_mode & 0o777, 0o600)
            data = log.read_text()
            self.assertNotIn(str(key), data)
            self.assertNotIn(str(peer), data)
            record = json.loads(data)
            self.assertEqual((record["id"], record["link"]), (token(key), token(peer)))
            mark("invalid", "not-a-uuid")
            with patch("map_chat.photo_timing.os.open", side_effect=OSError):
                mark("disk_failure", key)
            os.utime(marker, (1, 1))
            mark("expired", key)
            self.assertEqual(log.read_text(), data)
