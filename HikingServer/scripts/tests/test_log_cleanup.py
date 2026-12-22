from datetime import date
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import patch

from deployment.server.bin.cleanup_logs import clean, retention_days


class CleanupTests(TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def test_retention_by_calendar_day(self):
        config = self.root / ".deploy.env"
        config.write_text("LOG_RETENTION_DAYS=2\n")
        with patch.dict("os.environ", {}, clear=True):
            self.assertEqual(retention_days(config), 2)
            config.write_text("LOG_RETENTION_DAYS=0\n")
            with self.assertRaises(ValueError):
                retention_days(config)
        for day in ("2026-12-01", "2026-12-02", "2026-12-03", "2026-11-31"):
            directory = self.root / day
            directory.mkdir()
            (directory / "access.log").write_text("line")
            (directory / "notes.txt").write_text("notes")
        today = date(2026, 12, 3)
        self.assertEqual(clean(self.root, today, 2, dry_run=True), 1)
        self.assertEqual(clean(self.root, today, 2), 1)
        self.assertEqual(len(list(self.root.glob("*/access.log"))), 3)
        self.assertEqual(len(list(self.root.glob("*/notes.txt"))), 4)
