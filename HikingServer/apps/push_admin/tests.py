"""Isolated integration scenarios. All provider operations use a test double."""

import re
from datetime import timedelta
from zoneinfo import ZoneInfo
from uuid import uuid4
from unittest.mock import patch
from django.contrib.auth import get_user_model
from django.test import TestCase, override_settings
from django.urls import resolve, Resolver404
from django.utils.timezone import now
from rest_framework.test import APIClient
from accounts.services.device_session_service import DeviceSessionService
from notification_center.models import NotificationMessage
from push_mobile.models import Endpoint, Consent
from push_core.events import emit
from push_core.models import Delivery, Attempt, Notice
from .bridge import decision
from .models import Change, Audit, Member
from .catalog import OPERATIONS
from .tasks import batch

User = get_user_model()
BASE = "/api/admin/v1/notification-center/"


def campaign_time():
    local = (now() + timedelta(hours=1)).astimezone(ZoneInfo("Asia/Shanghai"))
    if local.hour >= 20:
        local += timedelta(days=1)
        return local.replace(hour=11)
    return local.replace(hour=11) if local.hour < 9 else local


@override_settings(
    APNS_TOPIC="cn.zhaodk.DreamHua",
    PUSH_ENVIRONMENT="sandbox",
    PUSH_EXTERNAL_ENABLED=False,
)
class AdminFlow(TestCase):
    def setUp(self):
        self.api = APIClient()
        self.user = User.objects.create_user(
            username="operator", is_staff=True, is_superuser=True
        )
        self.other = User.objects.create_user(
            username="reviewer", is_staff=True, is_superuser=True
        )
        self.member = User.objects.create_user(username="member")
        install = uuid4()
        session = DeviceSessionService.activate_session_on_login(
            user=self.member, bundle_id="cn.zhaodk.DreamHua", device_id=str(install)
        )
        self.ep = Endpoint.objects.create(
            installation_id=install,
            session=session,
            user=self.member,
            topic="cn.zhaodk.DreamHua",
            environment="sandbox",
            permission="authorized",
            token_cipher="secret-test-value",
            token_hmac="fake-hash",
            lease_until=now() + timedelta(days=1),
            binding_rev=12,
            token_generation=3,
            active=True,
        )
        self.reason = "用于场景测试的审批意见"
        self.ticket = "TEST-001"
        self.base = dict(
            title="徒步",
            body="有新的路线更新",
            locale="zh-Hans",
            channel="apns",
            scene="operation.campaign",
        )

    def call(
        self, op, params=None, ref=None, actor=None, status=200, key=None, **headers
    ):
        method, path, _ = OPERATIONS[op]
        self.api.force_authenticate(user=actor or self.user)
        path = re.sub("<[^>]+>", str(ref), path)
        r = getattr(self.api, method.lower())(
            BASE + path,
            {"env": "sandbox", **(params or {})},
            format="json",
            HTTP_IDEMPOTENCY_KEY=str(key or uuid4()),
            **headers
        )
        self.assertEqual(r.status_code, status, getattr(r, "data", None))
        self.assertNotIn("secret-test-value", str(r.data))
        return r.data.get("data")

    def approve(self, doc):
        request = self.call("M19", dict(doc, reason=self.reason))
        data = dict(decision="approve", comment=self.reason, digest=request["digest"])
        self.call("M20", data, request["id"], status=403)
        return self.call("M20", data, request["id"], actor=self.other)["approval_ref"]

    def submit(self, row):
        return self.approve(
            dict(
                target_type=row["kind"],
                target_id=row["id"],
                version=row["revision"],
                digest=row["digest"],
            )
        )

    def publish(self, row, previous=1):
        ref = self.submit(row)
        return self.call(
            "M21",
            dict(
                approval_ref=ref,
                digest=row["digest"],
                rollout=100,
                previous_rev=previous,
            ),
            row["id"],
        )

    def test_boundary(self):
        for url in (
            BASE + "notifications/send/",
            "/api/admin/v1/notifications/users/",
            BASE + "notifications/logs/apns/",
        ):
            with self.assertRaises(Resolver404):
                resolve(url)
        for op in OPERATIONS:
            self.call(op, {}, uuid4(), actor=self.member, status=403)
        self.call("M01", dict(env="production"), status=403)
        with override_settings(PUSH_ENVIRONMENT="production"):
            self.call("M16", dict(self.base, env="production"), status=403)
        self.assertTrue(Audit.objects.filter(result=403).exists())

    def test_drafts_and_review(self):
        self.call("M16", dict(self.base, body="https://example.org"), status=422)
        self.call("M16", dict(self.base, scene="membership.lifecycle"), status=422)
        seed = uuid4()
        row = self.call("M16", self.base, key=seed)
        self.assertEqual(self.call("M16", self.base, key=seed)["id"], row["id"])
        self.call("M16", dict(self.base, body="更新"), key=seed, status=409)
        d = dict(fields=dict(title="新消息"))
        self.call("M17", d, row["id"], status=428)
        row = self.call("M17", d, row["id"], HTTP_IF_MATCH='"1"')
        self.call("M17", d, row["id"], HTTP_IF_MATCH='"1"', status=412)
        self.assertEqual(
            "徒步",
            self.call("M18", dict(draft_id=row["id"]))["redacted_preview"]["title"],
        )
        self.publish(row)
        self.assertEqual(self.call("M15")["items"][0]["status"], "published")
        self.assertEqual(self.call("M26")["items"][0]["status"], "approved")
        second = self.publish(self.call("M16", dict(self.base, body="另一条路线")), 2)
        rollback = self.approve(dict(target_type="rollback", target_id=row["id"]))
        replacement = self.call(
            "M22", dict(source_version=row["id"], approval_ref=rollback), second["id"]
        )
        self.assertNotEqual(row["id"], replacement["id"])

    def test_policy_gate_suppression(self):
        n = emit(
            "im.direct",
            user_id=self.member.pk,
            key="direct",
            source_id="room",
            source_type="chat",
        )
        delivery = Delivery.objects.get(notice=n)
        self.assertNotIn("deny", decision(delivery))
        scope = "im.direct"
        self.assertEqual(62, self.call("M12")["pagination"]["total"])
        self.call("M13", ref=scope)
        self.call(
            "M14",
            dict(policy=dict(ttl=4000, enabled=True), ticket=self.ticket),
            scope,
            status=422,
            HTTP_IF_MATCH='"1"',
        )
        row = self.call(
            "M14",
            dict(policy=dict(ttl=80, enabled=True), ticket=self.ticket),
            scope,
            HTTP_IF_MATCH='"1"',
        )
        self.publish(row)
        self.assertEqual(80, decision(delivery)["ttl"])
        self.call(
            "M10", dict(expected_rev="1", enabled=False, reason=self.reason), scope
        )
        self.assertEqual("gate_closed", decision(delivery)["deny"])
        self.call(
            "M10", dict(expected_rev="2", enabled=True, reason=self.reason), scope
        )
        s = self.call(
            "M24",
            dict(
                channel="apns",
                target_ref=str(self.ep.pk),
                ticket=self.ticket,
                reason=self.reason,
                until=(now() + timedelta(days=1)).isoformat(),
            ),
        )
        self.assertEqual("manual_suppression", decision(delivery)["deny"])
        self.assertEqual(self.call("M23")["items"][0]["status"], "active")
        ref = self.approve(dict(target_type="release", target_id=s["suppression_id"]))
        self.call("M25", dict(approval_ref=ref, revision="1"), s["suppression_id"])
        self.assertNotIn("deny", decision(delivery))

    def test_records_trace_and_rates(self):
        n = emit(
            "im.direct",
            user_id=self.member.pk,
            key="direct",
            source_id="room",
            source_type="chat",
        )
        delivery = Delivery.objects.get(notice=n)
        delivery.status = "accepted"
        delivery.save()
        Attempt.objects.create(delivery=delivery, number=1, code=200, apns_id=uuid4())
        self.call("M05")
        self.call("M06", ref=n.intent_id)
        self.call("M07", ref="apns")
        data = self.call("M08", ref=delivery.id)
        retry = dict(
            reason=self.reason, ticket=self.ticket, expected_rev=data["revision"]
        )
        self.call("M09", retry, delivery.id, status=409)
        self.assertEqual(self.call("M11")["acceptance"], 1)
        self.assertEqual(self.call("M33")["series"], [])
        m = NotificationMessage.objects.create(
            user=self.member,
            channel="sms",
            payload={"code": "132452"},
            receiver_phone="8613800138000",
        )
        combined = self.call("M07", ref="all")
        self.assertEqual(len(combined["items"]), 2)
        self.assertNotIn("132452", str(combined))
        self.assertNotIn("8613800138000", str(combined))
        sms = self.call("M07", ref="sms")["items"][0]
        with patch(
            "notification_center.services.NotificationCenterService.query_sms_send_details_for_message",
            return_value=m,
        ):
            self.call("M37", dict(ticket=self.ticket), sms["id"])

    @patch("push_admin.operations.checks", return_value={"key_file": True})
    def test_sandbox_probe(self, _):
        data = dict(
            ticket=self.ticket, nonce=str(uuid4()), endpoint_ref=str(self.ep.id)
        )
        self.call("M02", data, status=409)
        with override_settings(PUSH_EXTERNAL_ENABLED=True):
            self.call("M02", data, status=404)
            with override_settings(
                PUSH_PROBE_WHITELIST={
                    str(self.ep.pk): (now() + timedelta(hours=1)).isoformat()
                }
            ):
                self.call("M01")
                p = self.call("M02", data)
                self.call("M02", dict(data, nonce=str(uuid4())), status=429)
                self.call(
                    "M04",
                    dict(
                        observed=True, build="unit", proof_ref="proof", test_case="fake"
                    ),
                    p["probe_id"],
                )
                state = self.call("M03", ref=p["probe_id"])
                self.assertTrue(state["observation"]["observed"])
                self.assertIsNone(state["accepted_at"])

    def test_exports(self):
        ref = self.approve(
            dict(target_type="export", report="audit", ticket=self.ticket)
        )
        row = self.call("M35", dict(approval_ref=ref))
        self.call("M34")
        self.call("M36", ref=row["export_id"], actor=self.other, status=404)
        key = self.call("M36", ref=row["export_id"])["download_ref"]
        file = self.call("M36", ref=row["export_id"], HTTP_X_DOWNLOAD_REF=key)
        self.assertIn("actor", file["csv"])
        self.call("M36", ref=row["export_id"], HTTP_X_DOWNLOAD_REF=key, status=410)

    def campaign(self):
        self.call("M27")
        consent = Consent.objects.create(
            user=self.member, topic="campaign", granted=True
        )
        schedule = campaign_time()
        template = self.publish(self.call("M16", self.base))
        args = dict(topic="campaign", schedule=schedule.isoformat())
        self.call("M28", dict(args, filters=dict(sql="unsupported")), status=422)
        aud = self.call("M28", args)
        self.assertEqual(1, aud["eligible"])
        snapshot = self.call(
            "M29",
            dict(
                estimate_id=aud["estimate_id"],
                topic="campaign",
                filter_hash=aud["filter_hash"],
            ),
        )
        self.assertTrue(Member.objects.filter(user=self.member).exists())
        row = self.call(
            "M31",
            dict(
                name="活动样例",
                schedule=args["schedule"],
                snapshot_id=snapshot["snapshot_id"],
                template_rev=template["id"],
                budget=dict(accounts=1, requests=1),
            ),
        )
        approval = self.submit(row)
        row = self.call(
            "M32",
            dict(
                action="start",
                expected_rev="1",
                approval_ref=approval,
                reason=self.reason,
            ),
            row["id"],
        )
        self.call("M30")
        self.call("M38", ref=row["id"])
        return row, schedule, consent

    def test_campaign_consent(self):
        row, schedule, consent = self.campaign()
        consent.granted = False
        consent.save()
        batch(row["id"], schedule)
        self.assertEqual(Notice.objects.count(), 0)
        self.assertEqual(Change.objects.get(pk=row["id"]).processed, 1)

    def test_campaign_pause_resume_terminate(self):
        row, schedule, _ = self.campaign()
        for a in ("pause", "resume", "terminate"):
            row = self.call(
                "M32",
                dict(action=a, expected_rev=row["revision"], reason=self.reason),
                row["id"],
            )
        batch(row["id"], schedule)
        self.assertEqual(Notice.objects.count(), 0)

    def test_budget_and_dispatch_idempotency(self):
        row, schedule, _ = self.campaign()
        batch(row["id"], schedule)
        batch(row["id"], schedule)
        self.assertEqual(Notice.objects.count(), 1)
        d = Delivery.objects.get()
        self.assertNotIn("deny", decision(d))
        self.assertEqual(decision(d)["deny"], "campaign_budget")

    def test_global_announcement_does_not_allow_targeting(self):
        schedule = (now() + timedelta(hours=1)).isoformat()
        args = dict(topic="announcement", schedule=schedule)
        self.call("M28", dict(args, filters=dict(build="123")), status=422)
        aud = self.call("M28", args)
        self.assertEqual(aud["eligible"], User.objects.filter(is_active=True).count())
        self.assertFalse(Consent.objects.exists())

    def test_route_requires_valid_public_target(self):
        schedule = campaign_time()
        Consent.objects.create(user=self.member, topic="route", granted=True)
        row = self.publish(self.call("M16", dict(self.base, scene="operation.route")))
        a = self.call("M28", dict(topic="route", schedule=schedule.isoformat()))
        snap = self.call(
            "M29",
            dict(
                topic="route",
                estimate_id=a["estimate_id"],
                filter_hash=a["filter_hash"],
            ),
        )
        self.call(
            "M31",
            dict(
                name="路线推荐",
                route_id=str(uuid4()),
                template_rev=row["id"],
                schedule=schedule.isoformat(),
                snapshot_id=snap["snapshot_id"],
                budget=dict(accounts=1, requests=1),
            ),
            status=404,
        )

    def test_analytics_matured_observations(self):
        from push_mobile.models import Observation

        n = emit(
            "im.direct",
            user_id=self.member.pk,
            key="direct",
            source_id="room",
            source_type="chat",
        )
        stamp = now() - timedelta(hours=25)
        Delivery.objects.filter(notice=n).update(
            accepted_at=stamp, status="accepted", created_at=stamp
        )
        Observation.objects.create(
            event_id=uuid4(),
            notice=n,
            endpoint=self.ep,
            user=self.member,
            kind="opened",
            at=stamp + timedelta(minutes=1),
        )
        for i in range(19):
            user = User.objects.create_user(username="anon-" + str(i))
            emit(
                "im.direct",
                user_id=user.pk,
                key="direct",
                source_id="room",
                source_type="chat",
            )
        data = self.call("M33", {"from": (now() - timedelta(days=2)).isoformat()})
        self.assertEqual(data["opened"], 1)
        self.assertEqual(data["matured"], 1)
        self.assertEqual(data["series"][0]["accounts"], 20)

    def test_disallowed_environment_and_rbac(self):
        from backoffice.rbac import bootstrap_admin_permissions
        from backoffice.models import (
            AdminRole,
            AdminUserRole,
            AdminRolePermission,
            AdminPermission,
        )

        bootstrap_admin_permissions()
        self.member.is_staff = True
        self.member.save()
        role = AdminRole.objects.create(name="客服", code="support")
        AdminUserRole.objects.create(user=self.member, role=role)
        AdminRolePermission.objects.create(
            role=role,
            permission=AdminPermission.objects.get(code="notification.channel.read"),
        )
        self.call("M01", actor=self.member, status=403)
        grant = AdminRolePermission.objects.create(
            role=role,
            permission=AdminPermission.objects.get(code="notification.sandbox"),
        )
        self.call("M01", actor=self.member)
        self.call("M02", actor=self.member, status=403)
        grant.delete()
        self.call("M01", actor=self.member, status=403)

    def test_variables_at_render_and_missing(self):
        row = self.call(
            "M16",
            dict(
                self.base,
                title="{brand}",
                body="{category} {date} {time}",
                scene="im.direct",
            ),
        )
        self.assertEqual(
            row["document"]["variables"], ["brand", "category", "date", "time"]
        )
        preview = dict(draft_id=row["id"], privacy="type")
        out = self.call("M18", preview)
        self.assertEqual(out["redacted_preview"]["body"], "消息 2026-12-22 09:30")
        self.assertLess(out["byte_size"], 4096)
        safe = self.call("M18", dict(preview, fixture="missing"))
        self.assertTrue(safe["fallback"])
        self.assertTrue(safe["unresolved"])
        self.assertNotIn("{", safe["redacted_preview"]["body"])
        self.call("M16", dict(self.base, body="{location}"), status=422)
        self.call("M16", dict(self.base, body="{time}" * 19), status=422)
        self.publish(row)
        n = emit(
            "im.direct",
            key="registered",
            source_type="chat",
            source_id="sample",
            user_id=self.member.id,
        )
        response = decision(Delivery.objects.get(notice=n))
        self.assertTrue(response["body"].startswith("消息 "))
        self.assertNotIn("{", response["body"])

    def test_last_observed_open_requires_actual_matching_completion(self):
        from .attribution import attribute
        from push_mobile.models import Observation

        start = now() - timedelta(hours=2)
        key = str(uuid4())
        n = emit(
            "outing.invited",
            key="inv",
            source_type="invite",
            source_id=key,
            user_id=self.member.pk,
        )
        Delivery.objects.filter(notice=n).update(
            accepted_at=start, status="accepted", created_at=start
        )
        n.intent.created_at = start
        n.intent.save()
        for offset in (20, 60):
            Observation.objects.create(
                event_id=uuid4(),
                notice=n,
                endpoint=self.ep,
                user=self.member,
                kind="opened",
                at=start + timedelta(seconds=offset),
            )
        ds = Delivery.objects.all()
        self.assertEqual(attribute(ds), [])
        self.assertEqual(attribute(ds, minimum=1)[0]["pending"], 1)
        emit(
            "outing.accepted",
            key="wrong",
            source_type="invite",
            source_id=key,
            user_id=self.other.pk,
            meta={"decision_actor_id": self.other.pk},
        )
        self.assertEqual(attribute(ds, minimum=1)[0]["completed"], 0)
        row = emit(
            "outing.accepted",
            key="correct",
            source_type="invite",
            source_id=key,
            user_id=self.other.pk,
            meta={"decision_actor_id": self.member.pk},
        )
        self.assertEqual(
            attribute(ds, minimum=1),
            [dict(kind="invite", opened=1, completed=1, pending=0, rate=1.0)],
        )
        self.assertNotIn("decision_actor_id", str(self.call("M06", ref=row.intent_id)))
        row.intent.created_at = start + timedelta(seconds=2)
        row.intent.save()
        self.assertEqual(attribute(ds, minimum=1)[0]["completed"], 0)
