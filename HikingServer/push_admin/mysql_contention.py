"""HK-30 T37–39, T45–51. Run only via scripts/verify_hk30_mysql.py --admin-contention.

A persistent four-process pool synchronises on a barrier before each operation.
All clients and credentials belong to the temporary instance. No APNs transport.
"""

from datetime import timedelta
from multiprocessing import get_context
import os
from unittest import skipUnless
from unittest.mock import patch
from uuid import uuid4

from django.conf import settings
from django.db import connection
from django.test import TransactionTestCase, override_settings
from django.utils.timezone import now
from rest_framework.test import APIClient

from accounts.services.device_session_service import DeviceSessionService
from backoffice.models import (
    AdminRole,
    AdminRolePermission,
    AdminPermission,
    AdminUserRole,
)
from backoffice.rbac import bootstrap_admin_permissions
from hiking_plans.models import Plan, Participant
from map_chat.models import Message, Room, Inbox
from push_core.events import emit
from push_core.models import Attempt, Delivery, Notice, RateSlot
from push_mobile.models import Consent
from scripts.hk30_admin_worker import configure, execute, request
from . import operations, tests as admin, test_acceptance as acceptance
from .bridge import decision
from .models import ActiveRule, Audit, Change, Audience


@skipUnless(
    os.getenv("HK30_ADMIN_MP") == "1" and connection.vendor == "mysql",
    "Requires private disposable MySQL",
)
class Contention(TransactionTestCase):
    setUp = admin.AdminFlow.setUp
    call = admin.AdminFlow.call
    submit = admin.AdminFlow.submit
    approve = admin.AdminFlow.approve
    publish = admin.AdminFlow.publish
    audience = acceptance.ConsoleAcceptance.audience
    people = acceptance.ConsoleAcceptance.people
    export = acceptance.ConsoleAcceptance.export

    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        conf = connection.settings_dict
        if not (
            conf["HOST"].startswith("/tmp/hk30-sql-")
            and conf["NAME"] == "hk30_tests"
            and not settings.PUSH_EXTERNAL_ENABLED
        ):
            raise RuntimeError("Isolated MYSQL required")
        ctx = get_context("spawn")
        cls.pool = ctx.Pool(4, initializer=configure, initargs=(ctx.Barrier(4),))
        cls.addClassCleanup(cls.pool.join)
        cls.addClassCleanup(cls.pool.terminate)

    def race(self, *jobs):
        self.assertEqual(len(jobs), 4)
        out = self.pool.map_async(execute, jobs, chunksize=1).get(90)
        self.assertEqual(len(set(i[0] for i in out)), 4)
        self.assertEqual(len(set(i[1] for i in out)), 4)
        values = [i[2] for i in out]
        print(
            "HK30",
            self._testMethodName,
            "OS workers",
            [i[0] for i in out],
            "DB sessions",
            [i[1] for i in out],
            "outcomes",
            values,
            flush=True,
        )
        return values

    def login(self, user):
        password = str(uuid4())
        user.set_password(password)
        user.save(update_fields=["password"])
        response = APIClient().post(
            "/api/admin/v1/auth/login/",
            dict(username=user.username, password=password),
            format="json",
        )
        self.assertEqual(response.status_code, 200)
        return response.data["data"]["access"]

    def role(self, name, *permissions):
        person = admin.User.objects.create_user(username=name, is_staff=True)
        role = AdminRole.objects.create(name=name, code=name)
        AdminUserRole.objects.create(user=person, role=role)
        for code in permissions:
            AdminRolePermission.objects.create(
                role=role,
                permission=AdminPermission.objects.get(code="notification." + code),
            )
        return self.login(person)

    def test_t37_review_competes_with_other_reviewers(self):
        row = self.call("M16", self.base)
        review = self.call(
            "M19",
            dict(
                target_type="template",
                target_id=row["id"],
                version=row["revision"],
                digest=row["digest"],
                reason=self.reason,
            ),
        )
        payload = dict(decision="approve", comment=self.reason, digest=review["digest"])
        tokens = [self.login(self.user), self.login(self.other)]
        for i in range(2):
            tokens.append(
                self.login(
                    admin.User.objects.create_user(
                        username=f"reviewer{i}", is_staff=True, is_superuser=True
                    )
                )
            )
        results = self.race(
            *[("http", token, "M20", payload, review["id"]) for token in tokens]
        )
        self.assertEqual(sorted(results), [200, 403, 409, 409])
        self.assertEqual(Change.objects.get(pk=row["id"]).status, "approved")
        self.assertEqual(Audit.objects.filter(action="review.decide").count(), 4)
        self.assertFalse(Delivery.objects.exists())

    def test_t38_only_one_publish_and_one_rollback(self):
        first = self.publish(self.call("M16", self.base))
        next_row = self.call("M16", dict(self.base, body="第二版"))
        ref = self.submit(next_row)
        token = self.login(self.user)
        job = (
            "http",
            token,
            "M21",
            dict(
                approval_ref=ref, digest=next_row["digest"], rollout=5, previous_rev=2
            ),
            next_row["id"],
        )
        self.assertEqual(sorted(self.race(*[job] * 4)), [200, 409, 409, 409])
        self.assertEqual(ActiveRule.objects.get().rollout, 5)
        recovery = self.approve(dict(target_type="rollback", target_id=first["id"]))
        job = (
            "http",
            token,
            "M22",
            dict(approval_ref=recovery, source_version=first["id"]),
            next_row["id"],
        )
        self.assertEqual(sorted(self.race(*[job] * 4)), [200, 409, 409, 409])
        active = ActiveRule.objects.get()
        self.assertEqual(active.change.digest, first["digest"])
        self.assertNotEqual(str(active.change_id), first["id"])
        self.assertEqual(active.rollout, 100)
        self.assertFalse(Delivery.objects.exists())

    def test_t39_four_senders_one_merged_notification(self):
        owner = self.member
        plan = Plan.objects.create(
            organizer=owner, client_uuid=uuid4(), lifecycle="confirmed", max_people=5
        )
        room = Room.objects.get(plan=plan)
        jobs = []
        for i in range(4):
            user = admin.User.objects.create_user(username=f"peer{i}")
            Participant.objects.create(
                plan=plan,
                user=user,
                status="accepted",
                confirmed_revision=plan.itinerary_revision,
                requested_at=now(),
            )
            auth = DeviceSessionService.activate_and_issue_tokens(
                user=user, bundle_id=settings.APNS_TOPIC, device_id=str(uuid4())
            )
            jobs.append(("im", auth["access_token"], room.uuid, 5))
        invitation = emit(
            "outing.invited",
            key=uuid4(),
            user_id=owner.id,
            source_type="invite",
            source_id=uuid4(),
            meta=dict(state="pending"),
        )
        self.assertEqual(self.race(*jobs), [[201] * 5] * 4)
        rows = Delivery.objects.filter(notice__user=owner, notice__group="chat")
        self.assertEqual(rows.count(), 20)
        self.assertEqual(rows.filter(status="superseded").count(), 19)
        self.assertEqual(Delivery.objects.get(notice=invitation).status, "waiting")
        pending = rows.get(status="waiting")
        messages = Message.objects.filter(room=room).order_by("publish_seq")
        self.assertEqual(
            pending.notice.intent.meta["publish_seq"], messages.last().publish_seq
        )
        from push_mobile.bridge import counters
        from push_core.policy import permitted

        self.assertEqual(counters(owner.pk)["chat_main"], 20)
        Inbox.objects.filter(room=room, user=owner).update(
            last_read_seq=messages[9].publish_seq
        )
        self.assertEqual(counters(owner.pk)["chat_main"], 10)
        self.assertFalse(permitted(pending.notice)[0])

    def test_t45_cross_topic_rate_mutex(self):
        for topic in ("route", "campaign"):
            Consent.objects.create(user=self.member, topic=topic, granted=True)

        def compete():
            rows = [
                emit(
                    "operation." + topic,
                    key=uuid4(),
                    user_id=self.member.pk,
                    source_type="campaign",
                    source_id=uuid4(),
                )
                for topic in ("route", "campaign") * 2
            ]
            return sum(self.race(*[("rate", n.id) for n in rows]))

        self.assertEqual(compete(), 1)
        RateSlot.objects.update(created_at=now() - timedelta(days=1))
        self.assertEqual(compete(), 1)
        RateSlot.objects.update(created_at=now() - timedelta(days=2))
        self.assertEqual(compete(), 0)
        self.assertEqual(RateSlot.objects.count(), 2)

    def test_t45_user_timezone_day_boundary(self):
        from push_mobile.models import Preference
        from push_mobile.bridge import effective
        from push_core.policy import reserve_rate
        from .campaigns import blocked
        from django.db import transaction
        from zoneinfo import ZoneInfo

        user = self.member
        for topic in ("route", "campaign"):
            Consent.objects.create(user=user, topic=topic, granted=True)
        # Both 10:00 UTC and 18:00 Shanghai are eligible. Yesterday 17:00 UTC
        # counts as 01:00 today in Shanghai, even if the account has travelled.
        at = now().astimezone(ZoneInfo("UTC")).replace(hour=10, minute=0)
        received = at - timedelta(hours=17)
        source = emit(
            "operation.route",
            key=uuid4(),
            user_id=user.pk,
            source_type="campaign",
            source_id=uuid4(),
        )
        source.intent.created_at = received
        source.intent.save(update_fields=["created_at"])
        RateSlot.objects.create(
            user=user, scope="marketing", intent=source.intent, created_at=received
        )
        self.assertEqual(blocked(user.pk, "campaign", "sandbox", at), "frequency")
        quiet = dict(effective(user.pk)["quiet"], zone="UTC")
        Preference.objects.update_or_create(
            user=user, defaults=dict(values={"quiet": quiet})
        )
        self.assertEqual(blocked(user.pk, "campaign", "sandbox", at), "")
        target = emit(
            "operation.campaign",
            key=uuid4(),
            user_id=user.pk,
            source_type="campaign",
            source_id=uuid4(),
        )
        with transaction.atomic(), patch("push_core.policy.now", return_value=at):
            prefs = effective(user.pk)
            prefs["quiet"]["zone"] = "Asia/Shanghai"
            self.assertFalse(reserve_rate(target, prefs))
            self.assertTrue(reserve_rate(target, effective(user.pk)))

    def test_t45_overlapping_approved_campaigns_share_daily_limit(self):
        from hiking_plans.test_extras import finishable_route

        _, version = finishable_route()
        doc, when, _ = self.audience(1)
        Consent.objects.create(user=self.member, topic="route", granted=True)
        route_tpl = self.publish(
            self.call("M16", dict(self.base, scene="operation.route"))
        )
        estimate = self.call("M28", dict(topic="route", schedule=when.isoformat()))
        snapshot = self.call(
            "M29",
            dict(
                topic="route",
                estimate_id=estimate["estimate_id"],
                filter_hash=estimate["filter_hash"],
            ),
        )
        second = dict(
            doc,
            snapshot_id=snapshot["snapshot_id"],
            template_rev=route_tpl["id"],
            route_id=str(version.route.uuid),
        )
        jobs = []
        for document in [doc, second]:
            row = self.call("M31", document)
            ref = self.submit(row)
            self.call(
                "M32",
                dict(
                    action="start",
                    approval_ref=ref,
                    reason=self.reason,
                    expected_rev=row["revision"],
                ),
                row["id"],
            )
            jobs.append(("overlap", row["id"], when))
        self.race(*(jobs * 2))
        self.assertEqual(Notice.objects.filter(group="operation").count(), 1)
        self.assertEqual(Delivery.objects.filter(status="waiting").count(), 1)

    def test_t46_duplicate_start_and_batch_claims(self):
        doc, when, users = self.audience(120)
        row = self.call("M31", doc)
        approval = self.submit(row)
        Consent.objects.filter(user__in=users[:8]).update(granted=False)
        token = self.login(self.user)
        start = (
            "http",
            token,
            "M32",
            dict(
                action="start",
                reason=self.reason,
                expected_rev=row["revision"],
                approval_ref=approval,
            ),
            row["id"],
        )
        self.assertEqual(sorted(self.race(*[start] * 4)), [200, 409, 409, 409])
        self.race(*[("batch", row["id"], when)] * 4)
        current = self.call("M38", ref=row["id"])
        self.assertEqual((current["processed"], current["batches"]), (50, 1))
        paused = self.call(
            "M32",
            dict(action="pause", reason=self.reason, expected_rev=current["revision"]),
            row["id"],
        )
        self.race(*[("batch", row["id"], when + timedelta(seconds=6))] * 4)
        self.assertEqual(self.call("M38", ref=row["id"])["processed"], 50)
        self.call(
            "M32",
            dict(action="resume", reason=self.reason, expected_rev=paused["revision"]),
            row["id"],
        )
        self.race(*[("batch", row["id"], when + timedelta(seconds=12))] * 4)
        final = self.call("M38", ref=row["id"])
        self.assertEqual(
            (final["processed"], final["excluded"], final["batches"]), (120, 8, 2)
        )
        self.assertEqual(Notice.objects.count(), 112)
        self.assertEqual(Notice.objects.values("user_id").distinct().count(), 112)
        self.assertFalse(Notice.objects.filter(user__in=users[:8]).exists())

    def test_t46_termination_preserves_first_acceptance_and_stops_claims(self):
        doc, when, _ = self.audience(52)
        row = self.call("M31", doc)
        approval = self.submit(row)
        ref = row["id"]
        self.call(
            "M32",
            dict(
                action="start",
                approval_ref=approval,
                reason=self.reason,
                expected_rev=row["revision"],
            ),
            ref,
        )
        self.race(*[("batch", ref, when)] * 4)
        first = Delivery.objects.filter(status="waiting").first()
        self.assertIsNotNone(first)
        first.accepted_at = when
        first.status = "accepted"
        first.save()
        before = self.call("M38", ref=ref)
        token = self.login(self.user)
        terminate = (
            "http",
            token,
            "M32",
            dict(
                action="terminate", reason=self.reason, expected_rev=before["revision"]
            ),
            ref,
        )
        self.assertEqual(self.race(*[terminate] * 4), [200] * 4)
        self.race(*[("batch", ref, when + timedelta(seconds=10))] * 4)
        final = self.call("M38", ref=ref)
        self.assertEqual((final["processed"], final["status"]), (50, "terminated"))
        self.assertEqual(Delivery.objects.filter(status="accepted").count(), 1)
        self.assertEqual(Delivery.objects.filter(status="cancelled").count(), 49)
        self.assertFalse(Delivery.objects.filter(status="waiting").exists())

    def test_t46_terminate_during_four_reservations(self):
        import time
        from django.db import transaction
        from push_mobile.models import Endpoint

        doc, when, _ = self.audience(51)
        row = self.call("M31", doc)
        ref = row["id"]
        self.call(
            "M32",
            dict(
                action="start",
                approval_ref=self.submit(row),
                reason=self.reason,
                expected_rev=row["revision"],
            ),
            ref,
        )
        self.race(*[("batch", ref, when)] * 4)
        before = self.call("M38", ref=ref)
        Endpoint.objects.update(capabilities={"alert": "enabled"})
        jobs = []
        for item in Delivery.objects.filter(status="waiting")[:4]:
            item.lease_id = uuid4()
            item.status = "leased"
            item.save()
            jobs.append(("prepare", item.pk, item.lease_id, when))
        self.assertEqual(len(jobs), 4)
        with transaction.atomic():
            Change.objects.select_for_update().get(pk=ref)
            pool_result = self.pool.map_async(execute, jobs, chunksize=1)
            # Wait for InnoDB to confirm each worker is actually blocked, not
            # merely scheduled. No sleep-based ordering assumption.
            with connection.cursor() as c:
                deadline = time.monotonic() + 10
                while True:
                    c.execute(
                        "SELECT COUNT(DISTINCT REQUESTING_THREAD_ID) FROM performance_schema.data_lock_waits WHERE BLOCKING_THREAD_ID = PS_CURRENT_THREAD_ID()"
                    )
                    if c.fetchone()[0] == 4:
                        break
                    if time.monotonic() > deadline:
                        self.fail("Four MySQL lock waits were not observed")
                    time.sleep(0.02)
            self.call(
                "M32",
                dict(
                    action="terminate",
                    reason=self.reason,
                    expected_rev=before["revision"],
                ),
                ref,
            )
        result = pool_result.get(30)
        self.assertEqual(len({p for p, _, _ in result}), 4)
        self.assertEqual(len({c for _, c, _ in result}), 4)
        self.assertTrue(all(stopped for _, _, stopped in result))
        self.assertEqual(Delivery.objects.filter(status="cancelled").count(), 50)
        self.assertFalse(Attempt.objects.exists())
        self.assertFalse(RateSlot.objects.exists())

    def test_t47_expired_or_modified_start(self):
        doc, _, _ = self.audience(1)
        row = self.call("M31", doc)
        ref = self.submit(row)
        token = self.login(self.user)
        Audience.objects.update(expires_at=now() - timedelta(seconds=1))
        payload = dict(
            action="start",
            reason=self.reason,
            expected_rev=row["revision"],
            approval_ref=ref,
        )
        bad = dict(payload, budget={"accounts": 120, "requests": 120})
        result = self.race(
            *[
                ("http", token, "M32", body, row["id"])
                for body in [payload, bad, payload, bad]
            ]
        )
        self.assertEqual(sorted(result), [409, 409, 422, 422])
        self.assertEqual(Change.objects.get(pk=row["id"]).status, "approved")
        self.assertFalse(Delivery.objects.exists())

    def test_t48_one_snapshot_during_concurrent_receipts(self):
        ids = []
        for user, ep in self.people(100):
            n = emit(
                "im.direct",
                user_id=user.id,
                key=uuid4(),
                source_type="chat",
                source_id=uuid4(),
            )
            ids.append(Delivery.objects.get(notice=n).id)
        original = operations.grouped_report

        def inject(*args):
            before = original(*args)
            self.race(*[("record", ids[i::4]) for i in range(4)])
            return before

        with patch("push_admin.operations.grouped_report", side_effect=inject):
            first = self.call("M33")
        after = self.call("M33")
        self.assertEqual(first["series"][0]["accepted"], 0)
        self.assertEqual(first["denominators"]["success"], 0)
        self.assertEqual(after["series"][0]["accepted"], 100)
        self.assertEqual(after["denominators"]["success"], 100)
        self.assertEqual(Attempt.objects.count(), 100)

    def test_t49_single_use_reference_race(self):
        pk, key = self.export("audit")
        token = self.login(self.user)
        job = ("download", token, pk, key)
        self.assertEqual(sorted(self.race(*[job] * 4)), [200, 410, 410, 410])
        self.assertFalse(Change.objects.get(pk=pk).download_hash)

    def test_t50_t51_role_login_gate_and_production_restore(self):
        bootstrap_admin_permissions()
        sandbox = self.role("test_sandbox", "sandbox", "gate.write", "review.submit")
        support = self.role("test_support", "sandbox", "delivery.read")
        duty = self.role(
            "test_production",
            "production",
            "gate.write",
            "review.submit",
            "review.decide",
        )
        reviewer = self.role("test_reviewer", "production", "review.decide")
        for token in [support, sandbox, duty, reviewer]:
            self.assertEqual(request(token, "M09", {}, uuid4()).status_code, 403)
        self.assertEqual(
            Audit.objects.filter(action="delivery.retry", result=403).count(), 4
        )
        stop = dict(enabled=False, expected_rev="1", reason=self.reason)
        self.assertEqual(request(support, "M10", stop, "apns").status_code, 403)
        self.assertEqual(request(duty, "M10", stop, "apns").status_code, 403)
        self.assertEqual(request(sandbox, "M10", stop, "apns").status_code, 200)
        n = emit(
            "im.direct",
            user_id=self.member.pk,
            key=uuid4(),
            source_type="chat",
            source_id=uuid4(),
        )
        self.assertEqual(
            decision(Delivery.objects.get(notice=n))["deny"], "gate_closed"
        )
        prod = {"env": "production"}
        with override_settings(PUSH_ENVIRONMENT="production"):
            self.assertEqual(
                request(sandbox, "M10", dict(stop, **prod), "apns").status_code, 403
            )
            self.assertEqual(
                request(duty, "M10", dict(stop, **prod), "apns").status_code, 200
            )
            response = request(
                duty,
                "M19",
                dict(
                    **prod, target_type="restore", target_id="apns", reason=self.reason
                ),
            )
            self.assertEqual(response.status_code, 200)
            review = response.data["data"]
            data = dict(
                **prod, decision="approve", digest=review["digest"], comment=self.reason
            )
            self.assertEqual(request(duty, "M20", data, review["id"]).status_code, 403)
            r = request(reviewer, "M20", data, review["id"])
            self.assertEqual(r.status_code, 200)
            restore = dict(
                **prod,
                enabled=True,
                expected_rev="2",
                reason=self.reason,
                approval_ref=r.data["data"]["approval_ref"],
            )
            self.assertEqual(request(duty, "M10", restore, "apns").status_code, 200)
            with patch(
                "push_admin.api.timezone.now",
                return_value=now() + timedelta(minutes=11),
            ):
                stale = request(
                    duty, "M10", dict(stop, **prod, expected_rev="3"), "apns"
                )
                self.assertEqual(stale.status_code, 403)
                self.assertIn("重新登录", stale.data["msg"])
        self.assertFalse(ActiveRule.objects.get(environment="sandbox").enabled)
        self.assertTrue(ActiveRule.objects.get(environment="production").enabled)
        self.assertEqual(
            Audit.objects.filter(action="gate.write", result=403).count(), 4
        )
        self.assertFalse(Attempt.objects.exists())
