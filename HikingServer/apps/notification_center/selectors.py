"""Recipient selection shared by campaign previews and delivery."""

from typing import Any

from django.conf import settings
from django.contrib.auth import get_user_model
from django.db.models import Q
from django.utils import timezone

from accounts.models import AccountDeviceSession, SocialIdentity

User = get_user_model()


def _coerce_positive_int(value, *, default: int, maximum: int | None = None) -> int:
    try:
        parsed = max(int(value or default), 1)
    except (TypeError, ValueError):
        parsed = default
    if maximum is not None:
        return min(parsed, maximum)
    return parsed


def _coerce_bool(value, *, default: bool) -> bool:
    if isinstance(value, bool):
        return value
    if value is None or value == "":
        return default
    text = str(value).strip().lower()
    if text in {"1", "true", "yes", "y"}:
        return True
    if text in {"0", "false", "no", "n"}:
        return False
    return default


def _coerce_optional_bool(value) -> bool | None:
    if isinstance(value, bool):
        return value
    if value is None or value == "":
        return None
    text = str(value).strip().lower()
    if text in {"1", "true", "yes", "y"}:
        return True
    if text in {"0", "false", "no", "n"}:
        return False
    return None


class RecipientQueries:
    @staticmethod
    def _phone_identity_queryset():
        return SocialIdentity.objects.filter(
            provider=SocialIdentity.Provider.PHONE
        ).exclude(provider_uid="")

    @staticmethod
    def _q_user_has_apns_notification_allowed() -> Q:
        return Q(
            endpoint__session__status="active",
            endpoint__active=True,
            endpoint__permission__in=("authorized", "provisional", "ephemeral"),
            endpoint__environment=settings.PUSH_ENVIRONMENT,
            endpoint__disabled=False,
            endpoint__lease_until__gt=timezone.now(),
        )

    @staticmethod
    def _q_user_has_push_capable_apns() -> Q:
        from push_mobile.bridge import endpoints

        return Q(pk__in=endpoints().values("user_id"))

    @staticmethod
    def _q_user_has_email_channel() -> Q:
        return Q(email__isnull=False) & ~Q(email="")

    @staticmethod
    def _q_user_has_sms_channel() -> Q:
        return Q(
            social_identities__provider=SocialIdentity.Provider.PHONE,
            social_identities__provider_uid__gt="",
        )

    @staticmethod
    def _q_user_has_any_notifiable_channel() -> Q:
        return (
            RecipientQueries._q_user_has_apns_notification_allowed()
            | RecipientQueries._q_user_has_email_channel()
            | RecipientQueries._q_user_has_sms_channel()
        )

    @staticmethod
    def _filter_user_queryset(
        *,
        q: str = "",
        only_enabled: bool = True,
        has_email: bool | None = None,
        has_sms: bool | None = None,
        has_apns: bool | None = None,
        is_active: bool | None = None,
    ):
        queryset = User.objects.all().order_by("-date_joined", "-id")
        if q:
            q_stripped = q.strip()
            search_q = (
                Q(username__icontains=q_stripped)
                | Q(email__icontains=q_stripped)
                | Q(
                    social_identities__provider=SocialIdentity.Provider.PHONE,
                    social_identities__provider_uid__icontains=q_stripped,
                )
            )
            if q_stripped.isdigit():
                search_q |= Q(id=int(q_stripped))
            queryset = queryset.filter(search_q)
        if is_active is not None:
            queryset = queryset.filter(is_active=is_active)

        if has_email is True:
            queryset = queryset.exclude(email="").filter(email__isnull=False)
        elif has_email is False:
            queryset = queryset.filter(Q(email="") | Q(email__isnull=True))

        if has_sms is True:
            queryset = queryset.filter(
                social_identities__provider=SocialIdentity.Provider.PHONE
            ).exclude(social_identities__provider_uid="")
        elif has_sms is False:
            queryset = queryset.exclude(
                id__in=RecipientQueries._phone_identity_queryset().values("user_id")
            )

        if has_apns is True:
            queryset = queryset.filter(RecipientQueries._q_user_has_push_capable_apns())
        elif has_apns is False:
            queryset = queryset.exclude(
                RecipientQueries._q_user_has_push_capable_apns()
            )

        if only_enabled:
            queryset = queryset.filter(
                RecipientQueries._q_user_has_any_notifiable_channel()
            )

        return queryset.distinct()

    @staticmethod
    def list_notification_users(
        *,
        q: str = "",
        page: int = 1,
        page_size: int = 20,
        only_enabled: bool = True,
        has_email: bool | None = None,
        has_sms: bool | None = None,
        has_apns: bool | None = None,
        is_active: bool | None = None,
    ) -> dict[str, Any]:
        page = _coerce_positive_int(page, default=1)
        page_size = _coerce_positive_int(page_size, default=20, maximum=100)
        only_enabled = _coerce_bool(only_enabled, default=True)
        has_email = _coerce_optional_bool(has_email)
        has_sms = _coerce_optional_bool(has_sms)
        has_apns = _coerce_optional_bool(has_apns)
        is_active = _coerce_optional_bool(is_active)

        queryset = RecipientQueries._filter_user_queryset(
            q=q,
            only_enabled=only_enabled,
            has_email=has_email,
            has_sms=has_sms,
            has_apns=has_apns,
            is_active=is_active,
        )
        total = queryset.count()
        offset = max(page - 1, 0) * page_size
        rows = list(queryset[offset : offset + page_size])
        user_ids = [u.id for u in rows]

        phone_identities = {
            identity.user_id: identity.provider_uid
            for identity in RecipientQueries._phone_identity_queryset().filter(
                user_id__in=user_ids
            )
        }
        stats_map: dict[int, dict[str, int]] = {}
        from push_mobile.bridge import endpoints

        for uid in user_ids:
            device_total = AccountDeviceSession.objects.filter(
                user_id=uid, status="active"
            ).count()
            capable = endpoints(uid).count()
            stats_map[uid] = dict(
                total_devices=device_total,
                notifications_enabled_devices=capable,
                enabled_push_devices=capable,
            )

        items = []
        for user in rows:
            stat = stats_map.get(
                user.id,
                {
                    "total_devices": 0,
                    "notifications_enabled_devices": 0,
                    "enabled_push_devices": 0,
                },
            )
            phone = phone_identities.get(user.id, "") or ""
            email = (user.email or "").strip()
            notifications_enabled_devices = int(
                stat.get("notifications_enabled_devices") or 0
            )
            enabled_push_devices = int(stat.get("enabled_push_devices") or 0)
            items.append(
                {
                    "id": user.id,
                    "username": user.username,
                    "email": email,
                    "phone_number": phone,
                    "is_active": user.is_active,
                    "date_joined": user.date_joined,
                    "last_login": user.last_login,
                    "total_devices": int(stat.get("total_devices") or 0),
                    "enabled_push_devices": enabled_push_devices,
                    "channels": {
                        "apns": notifications_enabled_devices > 0,
                        "email": bool(email),
                        "sms": bool(phone),
                    },
                }
            )

        return {
            "items": items,
            "pagination": {
                "page": page,
                "page_size": page_size,
                "total": total,
                "total_pages": (total + page_size - 1) // page_size
                if page_size > 0
                else 0,
            },
        }

    @staticmethod
    def resolve_target_user_ids(
        *,
        user_id: int | None = None,
        user_ids: list[int] | None = None,
        filters: dict | None = None,
    ) -> list[int]:
        if user_id:
            return [int(user_id)]
        if user_ids:
            return sorted({int(i) for i in user_ids if i})

        filters = filters or {}
        queryset = RecipientQueries._filter_user_queryset(
            q=(filters.get("q") or "").strip(),
            only_enabled=bool(filters.get("only_enabled", False)),
            has_email=filters.get("has_email"),
            has_sms=filters.get("has_sms"),
            has_apns=filters.get("has_apns"),
            is_active=filters.get("is_active"),
        )
        return list(queryset.values_list("id", flat=True))
