import logging
import unittest
from common.logging import BeatDispatchFilter


class TestBeatFilter(unittest.TestCase):
    def test_scope_and_window(self):
        allow = BeatDispatchFilter().filter

        def emit(t, task="a", level=logging.INFO, name="celery.beat"):
            msg = "Scheduler: Sending due task %s"
            rec = logging.LogRecord(name, level, "", 1, msg, (task,), None)
            rec.created = t
            return allow(rec)
        self.assertTrue(emit(0))
        self.assertFalse(emit(59))
        self.assertTrue(emit(59, "b"))
        self.assertTrue(emit(59, level=logging.ERROR))
        self.assertTrue(emit(59, name="celery.worker"))
        self.assertTrue(emit(60))

    def test_disabled(self):
        allow = BeatDispatchFilter(0).filter
        record = logging.LogRecord("celery.beat", 20, "", 1, "Scheduler: Sending due task x", (), None)
        self.assertTrue(allow(record) and allow(record))
