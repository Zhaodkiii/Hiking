"""Run against a disposable MySQL database. SQLite cannot exercise the row locks."""

from concurrent.futures import ThreadPoolExecutor
from datetime import timedelta
from threading import Barrier
from unittest import skipUnless
from unittest.mock import patch
from uuid import uuid4

from cryptography.fernet import Fernet
from django.conf import settings
from django.contrib.auth import get_user_model
from django.db import connection, connections
from django.test import TransactionTestCase, override_settings
from django.utils.timezone import now

from accounts.infrastructure.apns_provider import APNsProvider, Result
from accounts.models import AccountDeviceSession, TrustedDevice
from push_mobile.models import Endpoint

from .dispatch import process
from .events import emit
from .models import Attempt, Delivery, Notice


@skipUnless(connection.vendor == "mysql", "Requires MySQL/InnoDB row locks")
@override_settings(PUSH_EXTERNAL_ENABLED=True)
class WorkerContention(TransactionTestCase):
    def setUp(self):
        user = get_user_model().objects.create_user(username="hk30-user")
        ident = uuid4()
        device = TrustedDevice.objects.create(
            user=user, device_id=ident, bundle_id=settings.APNS_TOPIC
        )
        session = AccountDeviceSession.objects.create(
            user=user,
            device_id=ident,
            bundle_id=settings.APNS_TOPIC,
            trusted_device=device,
        )
        Endpoint.objects.create(
            user=user,
            session=session,
            installation_id=ident,
            environment="sandbox",
            topic=settings.APNS_TOPIC,
            active=True,
            token_generation=1,
            binding_rev=1,
            lease_until=now() + timedelta(days=1),
            permission="authorized",
            capabilities={"alert": "enabled"},
            token_hmac=uuid4().hex,
            token_cipher=Fernet(settings.PUSH_ENDPOINT_KEY).encrypt(b"aa").decode(),
        )
        self.kwargs = dict(
            scene="account.security",
            key="single",
            user_id=user.pk,
            source_type="service",
            source_id=uuid4(),
        )

    def compete(self, operation, n=6):
        ready = Barrier(n)

        def run(_):
            try:
                ready.wait(15)
                return operation()
            finally:
                connections.close_all()

        with ThreadPoolExecutor(max_workers=n) as executor:
            return list(executor.map(run, range(n)))

    def test_parallel_claims_and_duplicate_fact(self):
        ids = self.compete(lambda: emit(**self.kwargs).id)
        self.assertEqual(len(set(ids)), 1)
        self.assertEqual(Notice.objects.count(), 1)
        task = Delivery.objects.get()
        with patch.object(APNsProvider, "send", return_value=Result(200)) as send:
            self.assertEqual(sum(self.compete(lambda: process(task.pk))), 1)
            send.assert_called_once()
        self.assertEqual(Attempt.objects.count(), 1)
        task.refresh_from_db()
        self.assertEqual(task.status, "accepted")
