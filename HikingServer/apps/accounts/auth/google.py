"""Google installed-app authorization code exchange for OnTrail iOS."""
import secrets
import uuid

import httpx
import jwt
from django.conf import settings
from django.contrib.auth import get_user_model
from rest_framework import serializers
from rest_framework.permissions import AllowAny
from rest_framework.throttling import AnonRateThrottle
from rest_framework.views import APIView

from accounts.models import LoginAudit, SocialIdentity
from accounts.services.access_control_service import AccessControlService
from accounts.services.account_login_resolution_service import AccountLoginResolutionService
from accounts.services.identity_scope_service import IdentityScopeService
from accounts.services.login_audit_service import LoginAuditService
from common.exceptions import APIError
from common.response import success_response

_keys = jwt.PyJWKClient("https://www.googleapis.com/oauth2/v3/certs", timeout=6)


class GoogleCode(serializers.Serializer):
    bundle_id = serializers.CharField(max_length=128)
    device_id = serializers.CharField(max_length=128)
    device_secret = serializers.CharField(required=False, allow_blank=True, max_length=512)
    authorization_code = serializers.CharField(max_length=4096)
    code_verifier = serializers.RegexField(r"^[A-Za-z0-9._~-]{43,128}$")
    nonce = serializers.RegexField(r"^[A-Za-z0-9_-]{32,128}$")


class GoogleThrottle(AnonRateThrottle):
    scope = "google_login"
    rate = "30/min"


def verify_google_code(data):
    client = settings.GOOGLE_IOS_CLIENT_ID
    if not client or data["bundle_id"] != settings.GOOGLE_IOS_BUNDLE_ID:
        raise APIError("google_not_configured", code=40392, status_code=403)
    redirect = ".".join(reversed(client.split("."))) + ":/oauth2redirect"
    try:
        response = httpx.post("https://oauth2.googleapis.com/token", timeout=10, data={
            "grant_type": "authorization_code", "client_id": client, "redirect_uri": redirect,
            "code": data["authorization_code"], "code_verifier": data["code_verifier"],
        })
        if response.status_code in (400, 401):
            raise APIError("google_code_rejected", code=40191, status_code=401)
        response.raise_for_status()
        token = response.json()["id_token"]
        key = _keys.get_signing_key_from_jwt(token)
        claims = jwt.decode(token, key.key, algorithms=["RS256"], audience=client,
                            options={"require": ["iss", "aud", "exp", "iat", "sub", "nonce"],
                                     "strict_aud": True})
        if (claims["iss"] not in ("https://accounts.google.com", "accounts.google.com")
                or claims.get("azp", client) != client
                or not secrets.compare_digest(claims["nonce"], data["nonce"])
                or not isinstance(claims["sub"], str) or not claims["sub"].strip()
                or len(claims["sub"]) > 255):
            raise jwt.InvalidTokenError()
        return claims["sub"]
    except (httpx.HTTPError, jwt.exceptions.PyJWKClientConnectionError):
        raise APIError("google_unavailable", code=50371, status_code=503) from None
    except (jwt.PyJWTError, ValueError, KeyError, TypeError):
        raise APIError("invalid_google_identity", code=40192, status_code=401) from None


class GoogleLoginView(APIView):
    authentication_classes = []
    permission_classes = [AllowAny]
    throttle_classes = [GoogleThrottle]

    def post(self, request):
        form = GoogleCode(data=request.data)
        form.is_valid(raise_exception=True)
        data = form.validated_data
        bundle = data["bundle_id"]
        context = dict(device_id=data["device_id"], request_id=getattr(request, "request_id", "") or "",
                       ip_address=request.META.get("REMOTE_ADDR", "") or "",
                       user_agent=request.META.get("HTTP_USER_AGENT", "") or "")
        provider = LoginAudit.LoginProvider.GOOGLE
        try:
            subject = verify_google_code(data)
            scope = IdentityScopeService.resolve(bundle)
            owner = SocialIdentity.objects.filter(bundle_id=scope, provider=SocialIdentity.Provider.GOOGLE,
                                                  provider_uid=subject).values_list("user_id", flat=True).first()
            AccessControlService.check(user_id=owner, provider=provider, bundle_id=bundle, **context)

            # Google sub is the only identity. Never attach an account by matching a contact email.
            def create_user():
                return get_user_model().objects.create_user(username="google_" + uuid.uuid4().hex)

            result = AccountLoginResolutionService.resolve_verified_identity(
                provider=SocialIdentity.Provider.GOOGLE, normalized_provider_uid=subject,
                real_bundle_id=bundle, identity_scope=scope, device_secret=data.get("device_secret", ""),
                verified_claims={"sub": subject}, create_user=create_user, login_audit_provider=provider,
                **context,
            )
        except APIError as exc:
            LoginAuditService.write_failure_from_api_error(
                exc=exc, provider=provider, bundle_id=bundle, raw_claims={"failure_stage": "google_login"}, **context)
            raise
        return success_response(result, msg="google_login", code=0)
