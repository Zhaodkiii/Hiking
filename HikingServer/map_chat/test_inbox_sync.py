from datetime import timedelta
from unittest.mock import patch

from django.test import TestCase
from django.utils.timezone import now

from hiking_routes.models import Destination

from .models import Inbox, Message, Receipt, Room
from .test_chat import Base, public, uid


class InboxSyncTests(Base, TestCase):
    def sync(self, mode="bootstrap", status=200, **options):
        return self.call(
            "inbox/sync/", dict(mode=mode, request_id=uid(), **options), status=status
        )

    def test_unchanged_delta_does_not_reproject_or_issue_receipts(self):
        self.call(self.msg, public(), status=201)
        count = Receipt.objects.count()
        first = self.sync()
        self.assertEqual(first["upserts"][0]["latest_seq"], "1")
        self.assertEqual(first["services"]["unavailable"], [])
        with patch("map_chat.inbox_sync.project_row", side_effect=AssertionError):
            delta = self.sync("delta", token=first["next_token"])
        self.assertEqual(delta["state"], "unchanged")
        self.assertEqual(delta["upserts"], [])
        self.assertEqual(delta["next_token"], first["next_token"])
        self.assertEqual(Receipt.objects.count(), count)
        self.login(self.b)
        self.sync("delta", status=410, token=first["next_token"])

    def test_hidden_then_new_message_and_revoke(self):
        self.call(self.msg, public(), status=201)
        self.login(self.b)
        item = self.call(self.r + "me/", {"followed": True}, "patch")
        original = self.sync()
        self.assertEqual(original["counters"]["badge"], 1)
        self.call(
            self.r + "me/",
            {"hide": True, "expected_revision": item["revision"] + 1},
            "patch",
            status=409,
        )
        self.call(
            self.r + "me/",
            {"hide": True, "expected_revision": item["revision"]},
            "patch",
        )
        hidden = self.sync("delta", token=original["next_token"])
        self.assertEqual(hidden["removals"][0]["reason"], "hidden")
        self.assertEqual(hidden["counters"]["badge"], 0)
        self.login(self.a)
        self.call(self.msg, public("new"), status=201)
        self.login(self.b)
        visible = self.sync("delta", token=hidden["next_token"])
        self.assertEqual(visible["upserts"][0]["unread"], 2)
        self.dest.status = "hidden"
        self.dest.save()
        revoked = self.sync("delta", token=visible["next_token"])
        self.assertEqual(revoked["removals"][0]["reason"], "revoked")

    def test_expiration_without_event(self):
        self.call(self.msg, public(), status=201)
        Message.objects.update(expires_at=now() + timedelta(minutes=5))
        old = self.sync()
        with patch(
            "map_chat.inbox_sync.now", return_value=now() + timedelta(minutes=6)
        ):
            Message.objects.update(expires_at=now() - timedelta(seconds=1))
            delta = self.sync("delta", token=old["next_token"])
        self.assertIsNone(delta["upserts"][0]["preview"])

    def test_destination_beyond_socket_cap_and_independent_pages(self):
        for i in range(51):
            dest = Destination.objects.create(
                name=f"山{i}", region_code="CN", status="published"
            )
            Inbox.objects.create(
                user=self.a,
                room=Room.objects.get(destination=dest),
                folder="main",
                followed=True,
            )
        from django.db import connection
        from django.test.utils import CaptureQueriesContext

        with CaptureQueriesContext(connection) as queries:
            snap = self.sync(limit=50)
        self.assertLess(len(queries), 42, "公开地点首屏不能按行访问数据库")
        self.assertEqual(len(snap["upserts"]), 50)
        other = self.sync("continue", cursor=snap["next_cursor"])
        last = other["upserts"][0]["room_id"]
        self.login(self.b)
        self.call(f"rooms/{last}/messages/", public(), status=201)
        self.login(self.a)
        delta = self.sync("delta", token=snap["next_token"])
        self.assertEqual([r["room_id"] for r in delta["upserts"]], [last])
        self.assertEqual(delta["counters"]["unread_threads"], 1)
        self.sync("continue", cursor=snap["next_cursor"], status=410)
        repaired = self.sync("repair", room_ids=[last])
        self.assertEqual(repaired["upserts"][0]["unread"], 1)
        self.assertIsNone(repaired["next_token"])

    def test_search_normalization_pagination_and_window(self):
        for body in ("ＡＢＣ 1", "abc 2", "晴天"):
            self.call(self.msg, public(body), status=201)
        self.login(self.b)
        search = self.r + "message-search/"
        query = {"q": " AbＣ ", "limit": 1}
        first = self.call(search, query)
        self.assertEqual(first["items"][0]["body"], "abc 2")
        self.assertIsNone(first["coverage"])
        second = self.call(search, dict(query, cursor=first["next_cursor"]))
        self.assertEqual(second["items"][0]["body"], "ＡＢＣ 1")
        self.call(search, {"q": "晴", "cursor": first["next_cursor"]}, status=410)
        self.call(search, {"q": " "}, status=400)
        self.call(
            search, {"q": "x", "media_only": True, "location_only": True}, status=400
        )
        page = self.call(self.msg + "?limit=1")
        self.assertEqual(page["unread_count"], 3)
        self.assertFalse(page["coverage"]["reached_start"])
        window = self.call(self.msg + "?before_seq=3&after_seq=1")
        self.assertEqual([row["publish_seq"] for row in window["items"]], ["2"])
        self.assertEqual(window["coverage"]["hi"], "2")
        ctx = self.call(
            self.msg + page["first_unread_id"] + "/context/?before=1&after=1"
        )
        self.assertTrue(ctx["coverage"]["reached_start"])
        self.assertFalse(ctx["coverage"]["reached_end"])

    def test_service_summaries_are_scoped_and_independent(self):
        from django.db import DatabaseError

        from hiking_plans.extras_models import PlanNotification
        from hiking_plans.models import Plan

        self.assertIsNone(self.call("inbox/services/")["plan"])
        plan = Plan.objects.create(
            organizer=self.a,
            client_uuid=uid(),
            lifecycle="scheduled",
            max_people=4,
            title="不公开的行程",
        )
        PlanNotification.objects.create(
            recipient=self.a, plan=plan, plan_revision=1, kind="notice"
        )
        data = self.call("inbox/services/")
        self.assertEqual(data["plan"]["unread"], 1)
        self.assertNotIn(plan.title, data["plan"]["preview"])
        self.assertEqual(self.sync()["counters"]["badge"], 0)
        with patch("map_chat.inbox_sync.outing_service", side_effect=DatabaseError):
            partial = self.call("inbox/services/")
            self.assertEqual(partial["unavailable"], ["outing"])
            self.assertEqual(partial["plan"], data["plan"])
        self.login(self.b)
        self.assertIsNone(self.call("inbox/services/")["plan"])

    def test_unknown_column_is_diagnosable_without_leaking_sql(self):
        from django.db import OperationalError
        from django.test import override_settings

        from .test_chat import BASE

        request_id = uid()
        failure = OperationalError(
            1054,
            "Unknown column 'map_chat_inbox.mute_preference' in 'field list' private-value",
        )
        with (
            override_settings(IM_RAISE=False),
            patch("map_chat.inbox_sync.versions", side_effect=failure),
            self.assertLogs("map_chat.urls", level="ERROR") as logs,
        ):
            response = self.api.post(
                BASE + "inbox/sync/",
                {"mode": "bootstrap", "request_id": uid()},
                format="json",
                HTTP_X_REQUEST_ID=request_id,
            )
        self.assertEqual(response.status_code, 503)
        self.assertEqual(response.json()["data"]["request_id"], request_id)
        self.assertEqual(response["X-Request-ID"], request_id)
        self.assertNotIn("mute_preference", response.content.decode())
        self.assertIn("operation=syncInbox", logs.output[0])
        self.assertIn("db_code=1054", logs.output[0])
        self.assertIn("map_chat_inbox.mute_preference", logs.output[0])
        self.assertNotIn("private-value", logs.output[0])

    def test_schema_check_rejects_missing_columns_even_with_applied_migrations(self):
        from django.db import connection

        from .schema_checks import check_dev_server

        describe = connection.introspection.get_table_description

        def incomplete(cursor, table):
            return [
                col
                for col in describe(cursor, table)
                if col.name not in {"dialogue_opened_at", "mute_preference"}
            ]

        with patch.object(
            connection.introspection, "get_table_description", incomplete
        ):
            [error] = check_dev_server()
        self.assertEqual(error.id, "map_chat.E001")
        self.assertIn("dialogue_opened_at", error.msg)
        self.assertIn("mute_preference", error.msg)
