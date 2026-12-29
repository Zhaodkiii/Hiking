from django.urls import path

from accounts.auth.google import GoogleLoginView
from accounts.avatar_views import AvatarView
from accounts.auth.views import (
    AppleLoginView,
    CurrentSessionView,
    DeviceLoginView,
    LogoutView,
    PasswordLoginView,
    WebAppleLoginView,
    WebPhoneOTPRequestView,
    WebPhoneOTPVerifyView,
)
from accounts.device.views import DeviceRegisterView
from accounts.deactivation.views import AccountDeactivationView
from accounts.identity.views import (
    AccountIdentitiesView,
    BindIdentityView,
    ChangeIdentityView,
    IdentityVerificationRequestView,
    IdentityVerificationVerifyView,
)
from accounts.otp.views import (
    EmailOTPRequestView,
    EmailOTPVerifyView,
    PhoneOTPRequestView,
    PhoneOTPVerifyView,
)

urlpatterns = [
    path("accounts/me/avatar/", AvatarView.as_view()),
    path("accounts/me/avatar/uploads/", AvatarView.as_view(action="create")),
    path("accounts/me/avatar/uploads/<uuid:pk>/", AvatarView.as_view(action="detail")),
    path("accounts/me/avatar/uploads/<uuid:pk>/renew/", AvatarView.as_view(action="renew")),
    path("accounts/me/avatar/uploads/<uuid:pk>/complete/", AvatarView.as_view(action="complete")),
    # Auth
    path("auth/password/login/", PasswordLoginView.as_view(), name="password_login"),
    path("auth/google/login/", GoogleLoginView.as_view(), name="google_login"),
    path("auth/apple/login/", AppleLoginView.as_view(), name="apple_login"),
    path("auth/apple/web/login/", WebAppleLoginView.as_view(), name="apple_web_login"),
    path("auth/phone/web/otp/request/", WebPhoneOTPRequestView.as_view(), name="web_phone_otp_request"),
    path("auth/phone/web/otp/verify/", WebPhoneOTPVerifyView.as_view(), name="web_phone_otp_verify"),
    path("auth/device/login/", DeviceLoginView.as_view(), name="device_login"),
    path("auth/session/", CurrentSessionView.as_view(), name="auth_current_session"),
    path("auth/logout/", LogoutView.as_view(), name="auth_logout"),
    # OTP (email-first)
    path("otp/email/request/", EmailOTPRequestView.as_view(), name="email_otp_request"),
    path("otp/email/verify/", EmailOTPVerifyView.as_view(), name="email_otp_verify"),
    path("otp/phone/request/", PhoneOTPRequestView.as_view(), name="phone_otp_request"),
    path("otp/phone/verify/", PhoneOTPVerifyView.as_view(), name="phone_otp_verify"),
    # Account identity linking
    path("accounts/identities/", AccountIdentitiesView.as_view(), name="account_identities"),
    path(
        "accounts/identity-verification/request/",
        IdentityVerificationRequestView.as_view(),
        name="account_identity_verification_request",
    ),
    path(
        "accounts/identity-verification/verify/",
        IdentityVerificationVerifyView.as_view(),
        name="account_identity_verification_verify",
    ),
    path("accounts/identities/bind/", BindIdentityView.as_view(), name="account_identities_bind"),
    path("accounts/identities/change/", ChangeIdentityView.as_view(), name="account_identities_change"),
    # Trusted devices
    path("device/register/", DeviceRegisterView.as_view(), name="device_register"),
    # Deactivation (state machine + celery)
    path("deactivation/", AccountDeactivationView.as_view(), name="account_deactivation"),
]
