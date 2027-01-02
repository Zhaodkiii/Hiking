import json
import logging
from datetime import date
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest.mock import patch

from django.http import HttpResponse, StreamingHttpResponse
from django.test import RequestFactory, SimpleTestCase, override_settings

from backoffice.system_logs import service
from backoffice.system_logs.parsers import match_status, parse_log_line
from common.logging import (
    DateFolderTimedRotatingFileHandler,
    JsonFormatter,
    RequestIdFilter,
)
from common.middleware import request_logging_middleware as access
from common.middleware.request_id_middleware import RequestIdMiddleware
from common.request_context import request_id_var, task_id_var
from common.task_logging import HEADER, attach_request_id
from hiking_server import celery_app


class RequestPipelineTests(SimpleTestCase):
    def setUp(self):
        self.factory = RequestFactory()

    @patch.object(access, "API_IO_ENABLED", False)
    def test_disabled_io_and_final_response(self):
        request = self.factory.post("/api/new/", b"input", content_type="text/plain")

        def handle(req):
            self.assertFalse(req._read_started)
            req.user = SimpleNamespace(id=42, is_authenticated=True)
            return HttpResponse(status=304)

        with self.assertLogs("accounts.request") as captured:
            access.RequestLoggingMiddleware(handle)(request)
        self.assertEqual(len(captured.records), 1)
        self.assertEqual(captured.records[0].user_id, 42)
        self.assertEqual(captured.records[0].status_code, 304)

    @override_settings(LOG_SLOW_REQUEST_MS=100)
    def test_successful_slow_notification(self):
        request = self.factory.post("/api/v1/notifications/actions/")
        with (
            patch.object(access, "time") as clock,
            self.assertLogs("accounts.request") as captured,
        ):
            clock.perf_counter.side_effect = [1.0, 1.5]
            access.RequestLoggingMiddleware(lambda req: HttpResponse())(request)
        record = captured.records[0]
        self.assertTrue(record.slow)
        self.assertEqual(record.duration_ms, 500)
        self.assertEqual(record.levelno, logging.WARNING)
        row = parse_log_line(JsonFormatter().format(record))
        self.assertTrue(match_status(row, "slow"))
        self.assertFalse(match_status(row, "failed"))

    @override_settings(LOG_HEALTH_REQUESTS=False, LOG_SLOW_REQUEST_MS=0)
    def test_health_keeps_failures(self):
        with self.assertLogs("accounts.request") as captured:
            for status in (200, 503):
                access.RequestLoggingMiddleware(
                    lambda req: HttpResponse(status=status)
                )(self.factory.get("/health/"))
        self.assertEqual([r.status_code for r in captured.records], [503])

    @patch.object(access, "API_IO_ENABLED", True)
    @patch.object(access, "_LOG_IO_MAX_BODY_LEN", 1024)
    def test_map_window_logs_full_query_and_original_response(self):
        path = "/api/v1/hiking/map-window/?distance=all&layer=places"
        request = self.factory.get(path, HTTP_ACCEPT="application/json")
        payload = '{"data": {"name": "西湖", "points": [' + ",".join(["1"] * 53000) + ']}}'
        response = HttpResponse(payload, content_type="application/json")
        with self.assertLogs("accounts.api_io") as captured:
            access.RequestLoggingMiddleware(lambda req: response)(request)
        received, sent = captured.records
        self.assertIn(path, received.getMessage())
        self.assertIn(path, sent.getMessage())
        self.assertEqual(sent.response_body, payload)
        self.assertTrue(sent.getMessage().endswith(payload))
        self.assertEqual(sent.response_bytes, len(payload.encode("utf-8")))

    def test_stream_not_consumed(self):
        response = StreamingHttpResponse(iter([b"first", b"last"]))
        with self.assertLogs("accounts.request") as captured:
            access.RequestLoggingMiddleware(lambda req: response)(
                self.factory.get("/api/v1/files/")
            )
        self.assertIsNone(captured.records[0].response_bytes)
        self.assertEqual(list(response.streaming_content), [b"first", b"last"])

    def test_request_to_task_and_context_reset(self):
        @celery_app.task(name="tests.log_context_probe")
        def probe():
            downstream = {}
            attach_request_id(headers=downstream)
            return request_id_var.get(), task_id_var.get(), downstream

        self.addCleanup(celery_app.tasks.pop, probe.name, None)
        headers = {}

        def publish(request):
            attach_request_id(headers=headers)
            return HttpResponse()

        result = RequestIdMiddleware(publish)(
            self.factory.get("/", HTTP_X_REQUEST_ID="req-demo")
        )
        self.assertEqual(result["X-Request-ID"], "req-demo")
        self.assertEqual(headers[HEADER], "req-demo")
        self.assertIsNone(request_id_var.get())
        response = probe.apply(headers=headers, task_id="task-demo", throw=True).get()
        self.assertEqual(response, ("req-demo", "task-demo", headers))
        self.assertIsNone(request_id_var.get())
        self.assertIsNone(task_id_var.get())
        self.assertEqual(
            probe.apply(task_id="next-job", throw=True).get()[0], "next-job"
        )


class LogOutputTests(SimpleTestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)

    def test_json_timestamp_request_id_and_nested_fields(self):
        record = logging.makeLogRecord(
            dict(name="test", msg="测试", created=0, request_id="explicit")
        )
        record.context = {"number": float("nan"), "date": date(2026, 12, 1)}
        record.context["cycle"] = record.context
        RequestIdFilter().filter(record)
        parsed = json.loads(JsonFormatter().format(record))
        self.assertEqual(parsed["ts"], "1970-01-01T00:00:00+00:00")
        self.assertEqual(parsed["request_id"], "explicit")
        self.assertEqual(parsed["context"]["date"], "2026-12-01")

    def test_django_error_after_request_context_is_reset(self):
        record = logging.makeLogRecord(
            {"request": SimpleNamespace(request_id="original")}
        )
        RequestIdFilter().filter(record)
        self.assertEqual(record.request_id, "original")

    def test_rollover_and_failed_rotation_retry(self):
        handler = DateFolderTimedRotatingFileHandler("app.log", self.root, delay=True)
        self.addCleanup(handler.close)
        first = handler.current_date
        handler.emit(logging.makeLogRecord({"msg": "before"}))
        with patch.object(handler, "_date_name", return_value="2099-01-01"):
            with (
                patch.object(handler, "_dated_filename", side_effect=OSError),
                patch.object(handler, "handleError") as error,
            ):
                handler.emit(logging.makeLogRecord({"msg": "lost"}))
                error.assert_called_once()
                self.assertEqual(handler.current_date, first)
            handler.emit(logging.makeLogRecord({"msg": "after"}))
        self.assertEqual((self.root / first / "app.log").read_text(), "before\n")
        self.assertEqual((self.root / "2099-01-01/app.log").read_text(), "after\n")

    def test_large_log_window_keeps_original_detail_numbers(self):
        day = "2026-12-03"
        directory = self.root / day
        directory.mkdir()
        lines = [
            json.dumps(dict(message=str(i), status_code=200, slow=i % 2 == 0)) + "\n"
            for i in range(1, 9)
        ]
        (directory / "access.log").write_text("".join(lines))
        with (
            override_settings(LOG_ROOT=self.root),
            patch.object(service, "MAX_SCAN_LINES", 4),
            patch.object(service, "MAX_FILE_BYTES", len("".join(lines[-5:])) + 3),
        ):

            def query(**kwargs):
                return service.SystemLogService.query(
                    service.SystemLogQuery(date=day, module="access", **kwargs)
                )

            result = query(status="slow")
            self.assertTrue(result["scan_limited"])
            self.assertEqual([r["line_no"] for r in result["items"]], [8, 6])
            self.assertEqual(query(page=2, page_size=2)["items"][0]["line_no"], 6)
            self.assertEqual(query(order="asc")["items"][-1]["line_no"], 4)
            detail = service.SystemLogService.detail(
                date=day, module="access", line_no=6
            )
            self.assertEqual(detail["parsed"]["message"], "6")
