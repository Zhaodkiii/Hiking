from __future__ import annotations

from unittest.mock import patch

from django.contrib.auth import get_user_model
from django.test import TestCase

from accounts.models import SocialIdentity
from notification_center.business_scenes import (
    MEMBERSHIP_FALLBACK_ROUTING,
    sync_business_scenes,
)
from notification_center.models import (
    NotificationBusinessScene,
)
from notification_center.services import NotificationCenterService

User = get_user_model()


class MembershipFallbackRoutingCatalogTests(TestCase):
    def setUp(self):
        sync_business_scenes()

    def test_application_approved_uses_fallback_routing(self):
        scene = NotificationBusinessScene.objects.get(
            key="membership.pro_trial.application_approved"
        )
        self.assertEqual(scene.default_routing["mode"], "fallback")
        self.assertEqual(
            [step["channel"] for step in scene.default_routing["steps"]],
            ["apns", "email", "sms"],
        )

    def test_manually_granted_display_name_and_routing(self):
        scene = NotificationBusinessScene.objects.get(
            key="membership.pro_trial.manually_granted"
        )
        self.assertEqual(scene.display_name, "系统发放试用")
        self.assertEqual(scene.default_routing, MEMBERSHIP_FALLBACK_ROUTING)


class MembershipFallbackSendTests(TestCase):
    def setUp(self):
        sync_business_scenes()
        self.user = User.objects.create_user(
            username="membership-fallback",
            password="x",
            email="member@example.com",
        )
        SocialIdentity.objects.create(
            user=self.user,
            provider=SocialIdentity.Provider.PHONE,
            provider_uid="+8613800138000",
            bundle_id="com.example.app",
        )
        self.send_kwargs = dict(
            campaign_id=None,
            user_id=self.user.id,
            title="试用通知",
            body="body",
            payload={"type": "membership_pro_trial"},
            created_by_id=None,
            request_id="membership-fallback-test",
            business_scene="membership.pro_trial.manually_granted",
            business_reference_type="trial_application",
            business_id="99",
            idempotency_key="membership.pro_trial.manually_granted:99:test",
            source="unit-test",
        )

    @patch("notification_center.services.AliyunSMSProvider.send")
    @patch("notification_center.services.EmailProvider.send_notification")
    def test_membership_approval_freeze_includes_all_channels(
        self, email_send, sms_send
    ):
        with self.assertRaisesMessage(ValueError, "Use a published HK-30 scene"):
            NotificationCenterService.send_to_user_sync(
                channels=["apns", "email", "sms"], **self.send_kwargs
            )
        email_send.assert_not_called()
        sms_send.assert_not_called()

    def test_frozen_event_refuses_outbox(self):
        from push_core.events import emit
        from push_core.models import Intent

        with self.assertRaisesMessage(ValueError, "inactive_scene"):
            emit(
                "membership.lifecycle",
                key="frozen",
                source_type="membership",
                source_id="1",
                user_id=self.user.pk,
            )
        self.assertFalse(Intent.objects.exists())
