"""Verify a mobile Google ID token without any Google network calls."""

import base64
import hashlib
import secrets
import time
import uuid

import jwt
from django.conf import settings
from django.contrib.auth import get_user_model
from django.core.cache import caches
from redis.exceptions import RedisError
from rest_framework import serializers
from rest_framework.permissions import AllowAny
from rest_framework.throttling import AnonRateThrottle
from rest_framework.views import APIView

from accounts.auth.google_keys import active_keys
from accounts.models import LoginAudit, SocialIdentity
from accounts.services.access_control_service import AccessControlService
from accounts.services.account_login_resolution_service import (
    AccountLoginResolutionService,
)
from accounts.services.identity_scope_service import IdentityScopeService
from accounts.services.login_audit_service import LoginAuditService
from common.exceptions import APIError
from common.response import success_response


class GoogleToken(serializers.Serializer):
    platform = serializers.ChoiceField(choices=("ios", "android"), default="ios")
    bundle_id = serializers.CharField(max_length=128)
    device_id = serializers.CharField(max_length=128)
    code_verifier = serializers.RegexField(r"^[A-Za-z0-9+/]{43}=$")
    device_secret = serializers.CharField(
        required=False, allow_blank=True, max_length=512
    )
    id_token = serializers.CharField(max_length=16384)


class GoogleThrottle(AnonRateThrottle):
    scope = "google_login"
    rate = "30/min"


def check_client(data):
    android = data.get("platform") == "android"
    audience = settings.GOOGLE_ANDROID_WEB_CLIENT_ID if android else settings.GOOGLE_IOS_CLIENT_ID
    presenters = settings.GOOGLE_ANDROID_CLIENT_IDS if android else {audience}
    if not audience or not presenters or data["bundle_id"] != settings.GOOGLE_IOS_BUNDLE_ID:
        raise APIError("google_not_configured", code=40392, status_code=403)
    return audience, presenters


def verify_google_token(data):
    client, presenters = check_client(data)
    token = data["id_token"]
    keys = active_keys()
    try:
        header = jwt.get_unverified_header(token)
        if header.get("alg") != "RS256" or not isinstance(header.get("kid"), str):
            raise jwt.InvalidTokenError()
        key = keys.get(header["kid"])
        if key is None:
            raise APIError("google_key_unavailable", code=50371, status_code=503)
        claims = jwt.decode(
            token,
            key,
            algorithms=["RS256"],
            audience=client,
            options={
                "require": ["iss", "aud", "exp", "iat", "sub", "nonce"],
                "strict_aud": True,
            },
        )
        if (
            claims["iss"] not in ("https://accounts.google.com", "accounts.google.com")
            or claims.get("azp", client) not in presenters
            or not isinstance(claims["nonce"], str)
            or not claims["nonce"].isascii()
            or int(claims["iat"]) < time.time() - 300
            or not isinstance(claims["sub"], str)
            or not claims["sub"].strip()
            or len(claims["sub"]) > 255
        ):
            raise jwt.InvalidTokenError()
        binding = f"{data['bundle_id']}:{data['device_id']}:{data['code_verifier']}"
        nonce = base64.b64encode(hashlib.sha256(binding.encode()).digest()).decode()
        if not secrets.compare_digest(claims["nonce"], nonce):
            raise jwt.InvalidTokenError()
        # One atomic Redis SET NX across all API workers. Only fresh tokens are accepted.
        if not caches["map_chat"].add("google:used:" + nonce, 1, timeout=360):
            raise jwt.InvalidTokenError()
        return claims["sub"]
    except RedisError:
        raise APIError("google_unavailable", code=50371, status_code=503) from None
    except (jwt.PyJWTError, ValueError, KeyError, TypeError, OverflowError):
        raise APIError("invalid_google_identity", code=40192, status_code=401) from None


class GoogleLoginView(APIView):
    authentication_classes = ()
    permission_classes = (AllowAny,)
    throttle_classes = (GoogleThrottle,)

    def post(self, request):
        form = GoogleToken(data=request.data)
        form.is_valid(raise_exception=True)
        data = form.validated_data
        bundle = data["bundle_id"]
        context = {
            "device_id": data["device_id"],
            "request_id": getattr(request, "request_id", "") or "",
            "ip_address": request.META.get("REMOTE_ADDR", "") or "",
            "user_agent": request.META.get("HTTP_USER_AGENT", "") or "",
        }
        provider = LoginAudit.LoginProvider.GOOGLE
        try:
            subject = verify_google_token(data)
            scope = IdentityScopeService.resolve(bundle)
            owner = (
                SocialIdentity.objects.filter(
                    bundle_id=scope,
                    provider=SocialIdentity.Provider.GOOGLE,
                    provider_uid=subject,
                )
                .values_list("user_id", flat=True)
                .first()
            )
            AccessControlService.check(
                user_id=owner, provider=provider, bundle_id=bundle, **context
            )

            # Google sub is the only identity. Never attach an account by matching a contact email.
            def create_user():
                return get_user_model().objects.create_user(
                    username="google_" + uuid.uuid4().hex
                )

            result = AccountLoginResolutionService.resolve_verified_identity(
                provider=SocialIdentity.Provider.GOOGLE,
                normalized_provider_uid=subject,
                real_bundle_id=bundle,
                identity_scope=scope,
                device_secret=data.get("device_secret", ""),
                verified_claims={"sub": subject},
                create_user=create_user,
                login_audit_provider=provider,
                **context,
            )
        except APIError as exc:
            LoginAuditService.write_failure_from_api_error(
                exc=exc,
                provider=provider,
                bundle_id=bundle,
                raw_claims={"failure_stage": "google_login"},
                **context,
            )
            raise
        return success_response(result, msg="google_login", code=0)
