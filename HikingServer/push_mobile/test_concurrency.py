"""Real independent connections and synchronized HTTP requests for HK-30.

Run with scripts/verify_hk30_mysql.py. SQLite cannot exercise these locks.
APNs always uses the test double installed by _Mobile.isolate.
"""

from concurrent.futures import ThreadPoolExecutor
from threading import Barrier
from unittest import skipUnless
from uuid import uuid4

from django.conf import settings
from django.db import connection, connections
from django.test import TransactionTestCase, override_settings
from rest_framework.test import APIClient

from accounts.services.device_session_service import DeviceSessionService
from hiking_plans import test_outings, test_plans
from hiking_plans.models import OutingInvite, Participant
from map_chat.models import Message
from push_core.models import Delivery, Notice

from .bridge import decrypt_token, endpoints
from .test_cross_device import _Mobile


@skipUnless(connection.vendor == "mysql", "Requires MySQL/InnoDB row locks")
@override_settings(PUSH_EXTERNAL_ENABLED=True, PUSH_ENVIRONMENT="sandbox")
class InstallationRaces(_Mobile, TransactionTestCase):
    write = test_plans.PlanWorkflowTests.write
    get = test_plans.PlanWorkflowTests.get
    create_plan = test_plans.PlanWorkflowTests.create_plan
    draft_data = test_plans.PlanWorkflowTests.draft_data
    apply = test_plans.PlanWorkflowTests.apply
    register = test_outings.OutingTests.register
    direct_invite = test_outings.OutingTests.direct_invite

    def setUp(self):
        self.isolate()
        test_plans.PlanWorkflowTests.setUpTestData.__func__(self)
        test_plans.PlanWorkflowTests.setUp(self)

    def compete(self, operations):
        barrier = Barrier(len(operations))

        def submit(op):
            client, method, path, payload = op
            try:
                barrier.wait(20)
                return getattr(client, method)(
                    path, payload, format="json", HTTP_IDEMPOTENCY_KEY=str(uuid4())
                )
            finally:
                connections.close_all()

        with ThreadPoolExecutor(max_workers=len(operations)) as pool:
            return list(pool.map(submit, operations))

    def test_t03_ten_concurrent_token_callbacks(self):
        installation = str(uuid4())
        tokens = DeviceSessionService.activate_and_issue_tokens(
            user=self.reader, bundle_id=settings.APNS_TOPIC, device_id=installation
        )
        ops = []
        for rev in range(1, 11):
            client = APIClient()
            client.credentials(HTTP_AUTHORIZATION="Bearer " + tokens["access_token"])
            body = {
                "installation_id": installation,
                "registration_rev": str(rev),
                "environment": "sandbox",
                "topic": settings.APNS_TOPIC,
                "token_hex": uuid4().hex * 2,
                "permission": "authorized",
                "capabilities": {"alert": "enabled", "badge": "enabled"},
                "client_build": "test",
            }
            ops.append(
                (client, "put", "/api/v1/notifications/endpoints/current/", body)
            )
        responses = self.compete(ops)
        self.assertEqual(responses[-1].status_code, 200)
        for response in responses:
            if response.status_code != 200:
                self.assertEqual(response.status_code, 409)
                self.assertEqual(response.data["error"]["code"], "GENERATION_STALE")
        ep = endpoints().get()
        self.assertEqual(ep.registration_rev, 10)
        self.assertEqual(decrypt_token(ep), ops[-1][-1]["token_hex"])

    def test_t19_concurrent_decisions(self):
        self.bind(self.session(self.reader))
        live, path = self.create_plan()
        item = self.apply(self.member_api, path, live["itinerary_revision"])
        endpoint = (
            "/api/v1/hiking/"
            + path
            + "applications/"
            + item["application_id"]
            + "/decision/"
        )
        actions = ["approve", "reject"]
        calls = [
            (
                self.session(self.host),
                "post",
                endpoint,
                {"decision": action, "revision": item["revision"]},
            )
            for action in actions
        ]
        responses = self.compete(calls)
        codes = [response.status_code for response in responses]
        self.assertEqual(sorted(codes), [200, 409])
        winner = codes.index(200)
        status = ["accepted", "rejected"][winner]
        self.assertEqual(Participant.objects.get().status, status)
        self.assertEqual(responses[winner].data["data"]["status"], status)
        rows = Notice.objects.filter(
            user=self.reader,
            intent__scene__in=(
                "plan.application_approved",
                "plan.application_rejected",
            ),
        )
        self.assertEqual(
            rows.get().intent.scene,
            ["plan.application_approved", "plan.application_rejected"][winner],
        )
        self.drain()
        self.outgoing.assert_called_once()

    def test_t23_accept_vs_revoke_invitation(self):
        phone = self.session(self.reader)
        self.bind(phone)
        outing = self.register(self.member_api)
        room, ref = self.direct_invite(self.host_api, outing)
        self.drain()
        self.outgoing.assert_called_once()
        self.assertEqual(self.u(phone, "counters/", method="get")["pending"], 1)
        actions = [(phone, "accept"), (self.session(self.host), "revoke")]
        calls = [
            (client, "post", "/api/v1/hiking/outings/" + action + "/", {"id": ref})
            for client, action in actions
        ]
        responses = self.compete(calls)
        codes = [result.status_code for result in responses]
        self.assertEqual(sorted(codes), [200, 409])
        state = ["accepted", "revoked"][codes.index(200)]
        self.assertEqual(OutingInvite.objects.get().state, state)
        self.assertEqual(Message.objects.filter(uuid=ref).count(), 1)
        self.assertEqual(
            self.get(self.member_api, "outings/chat/?room_id=" + room)["cards"][0][
                "state"
            ],
            state,
        )
        self.assertEqual(self.u(phone, "counters/", method="get")["pending"], 0)
        self.assertEqual(
            Delivery.objects.filter(
                notice__intent__scene="outing.invited", status="accepted"
            ).count(),
            1,
        )
        self.assertEqual(
            Notice.objects.filter(
                intent__source_id=ref,
                intent__scene__in=("outing.accepted", "outing.revoked"),
            ).count(),
            1,
        )
