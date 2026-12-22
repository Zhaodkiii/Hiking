"""Safe local verification of push wiring, without making any APNs request."""

from django.conf import settings
from django.core.management.base import BaseCommand, CommandError
from django.urls import resolve

from cryptography.fernet import Fernet
from accounts.infrastructure.apns_provider import APNsProvider
from push_core.catalog import SCENES
from push_core.payload import validator
from push_mobile.urls import urlpatterns


class Command(BaseCommand):
    help = "Check push configuration, permissions and signature locally. No network request."

    def add_arguments(self, parser):
        parser.add_argument("--require-delivery", action="store_true")
        parser.add_argument("--check-credentials", action="store_true")

    def handle(self, *args, **options):
        from push_admin.catalog import SCENES as registered
        import jwt
        from cryptography.hazmat.primitives import serialization

        errors = []
        if len(SCENES) != 62 or SCENES.keys() != registered.keys():
            errors.append("scene catalog mismatch")
        if sum(len(t.callback.view_initkwargs["handlers"]) for t in urlpatterns) != 22:
            errors.append("mobile API registration")
        resolve("/api/admin/v1/notification-center/channel-settings/")
        validator.check_schema(validator.schema)
        if options["require_delivery"] and not settings.PUSH_EXTERNAL_ENABLED:
            errors.append("external sending disabled")
        check = settings.PUSH_EXTERNAL_ENABLED or options["check_credentials"]
        if check or settings.PUSH_ENDPOINT_KEY:
            try:
                Fernet(settings.PUSH_ENDPOINT_KEY)
            except (ValueError, TypeError):
                errors.append("invalid PUSH_ENDPOINT_KEY")
        if check:
            if settings.APNS_TOPIC != "cn.zhaodk.DreamHua":
                errors.append("unexpected APNs topic")
            if settings.PUSH_ENVIRONMENT == "production" and settings.DEBUG:
                errors.append("debug service cannot send production alerts")
            try:
                token = APNsProvider._build_jwt()
                public = serialization.load_pem_private_key(
                    APNsProvider._load_private_key(), password=None
                ).public_key()
                jwt.decode(
                    token,
                    public,
                    algorithms=["ES256"],
                    issuer=settings.APNS_TEAM_ID,
                    options={"require": ["iat", "iss"]},
                )
            except Exception:
                errors.append("APNs private key, mode or local signature")
        if errors:
            raise CommandError(", ".join(errors))
        self.stdout.write(
            "HK-30 checks passed. environment=%s external=%s signature_checked=%s"
            % (settings.PUSH_ENVIRONMENT, settings.PUSH_EXTERNAL_ENABLED, check)
        )
