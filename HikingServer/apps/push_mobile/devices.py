import re
from datetime import timedelta
from secrets import randbits

from cryptography.fernet import Fernet
from django.conf import settings
from django.db.models import F
from django.utils.timezone import now

from push_core.models import Delivery, Notice

from .bridge import PERMITTED, effective, endpoints, revoke_bindings
from .http import (
    Problem,
    date,
    digest,
    envelope,
    fields,
    limit,
    match,
    missing,
    require,
    revision,
    uuid,
)
from .models import Endpoint, Observation


def installation(request, value):
    require(uuid(value) == uuid(request.install.device_id))


def endpoint(request):
    return Endpoint.objects.filter(
        session=request.install,
        session_version=request.install.session_version,
        user=request.user,
    ).first()


def observe(request, data):
    require(request.install.bundle_id == settings.APNS_TOPIC and settings.APNS_TOPIC)
    permission = data["permission"]
    require(permission in (*PERMITTED, "notDetermined", "denied", "unknown"))
    caps = data["capabilities"]
    fields(caps, "", "alert sound badge lock_screen notification_center")
    require(
        all(value in ("enabled", "disabled", "unsupported") for value in caps.values())
    )
    rev = revision(data["registration_rev"])
    ep, _ = Endpoint.objects.select_for_update().get_or_create(
        session=request.install,
        defaults={
            "user": request.user,
            "installation_id": uuid(request.install.device_id),
            "topic": settings.APNS_TOPIC,
            "environment": settings.PUSH_ENVIRONMENT,
        },
    )
    if ep.session_version != request.install.session_version:
        ep.registration_rev = 0
        ep.observed_at = None
        ep.session_version = request.install.session_version
    if rev < ep.registration_rev or (
        rev == ep.registration_rev
        and ep.observed_at
        and (permission != ep.permission or caps != ep.capabilities)
    ):
        raise Problem(
            "GENERATION_STALE",
            409,
            "请重新读取系统通知设置",
            current_rev=str(ep.registration_rev),
        )
    ep.permission = permission
    ep.capabilities = caps
    ep.registration_rev = rev
    ep.observed_at = date(data["observed_at"]) if "observed_at" in data else now()
    if permission not in PERMITTED:
        # "Not asked" must never be presented as a refusal. A remote device
        # stop, however, outlives a later local permission observation.
        state = "denied" if permission == "denied" else "unregistered"
        if ep.active:
            revoke_bindings(pk=ep.pk, state=state)
            ep.revoked_at = now()
        ep.active = False
        ep.state = "disabled" if ep.disabled else state
        ep.token_cipher = ""
        ep.token_hmac = None
    elif not ep.active and ep.state == "denied":
        ep.state = "unregistered"
    return ep


def permission(request, data):
    fields(data, "permission capabilities observed_at registration_rev")
    ep = observe(request, data)
    ep.save()
    return {
        "state": ep.state,
        "observed_rev": str(ep.registration_rev),
        "refresh_required": ep.permission in PERMITTED
        and not ep.active
        and not ep.disabled,
    }


def replay_bind(request, result):
    ep = endpoint(request)
    if (
        not ep
        or not ep.active
        or str(ep.binding_rev) != result["binding_rev"]
        or str(ep.token_generation) != result["token_generation"]
    ):
        raise Problem("GENERATION_STALE", 409, "登记已失效")
    return dict(**result, revoke_handle=digest("revoke", ep.id, ep.binding_rev))


def bind(request, data):
    fields(
        data,
        "installation_id token_hex environment topic registration_rev permission capabilities client_build",
        "explicit_enable transport",
    )
    limit("bind", request.install.pk, 10)
    installation(request, data["installation_id"])
    require(
        data["topic"] == settings.APNS_TOPIC
        and data["environment"] == settings.PUSH_ENVIRONMENT
    )
    raw = data["token_hex"]
    require(
        isinstance(raw, str) and len(raw) % 2 == 0 and re.fullmatch("[A-Fa-f0-9]+", raw)
    )
    require(
        isinstance(data["client_build"], str) and 0 < len(data["client_build"]) <= 64
    )
    require(type(data.get("explicit_enable", False)) is bool)
    transport = data.get("transport", "apns")
    require(transport in ("apns", "fcm"))
    if transport == "fcm":
        from push_core.fcm import configured

        if not configured():
            raise Problem("CHANNEL_UNAVAILABLE", 503, "安卓推送未配置")
        require(40 <= len(raw) <= 8192)
        decoded = bytes.fromhex(raw)
        require(re.fullmatch(rb"[a-zA-Z0-9_:=-]+", decoded))
        # APNs tokens are strictly hex. A provider prefix inside the sealed value
        # keeps FCM fingerprints and dispatch separate without changing iOS endpoints.
        raw = "fcm:" + decoded.decode("ascii")
    else:
        raw = raw.lower()
    current = endpoint(request)
    ep = observe(request, data)
    if ep.disabled and not data.get("explicit_enable"):
        raise Problem("ENDPOINT_DISABLED", 403, "该设备已停用，请确认后重新开启")
    require(ep.permission in PERMITTED)
    fingerprint = digest("token", raw)
    if (
        current
        and current.token_hmac
        and current.token_hmac != fingerprint
        and ep.registration_rev == current.registration_rev
    ):
        raise Problem("GENERATION_STALE", 409, "令牌版本冲突")
    if (
        ep.state in ("revoked", "invalid", "quarantined")
        and current
        and ep.registration_rev <= current.registration_rev
    ):
        raise Problem("GENERATION_STALE", 409, "需要新的登记版本")
    owner = (
        Endpoint.objects.select_for_update()
        .filter(environment=ep.environment, topic=ep.topic, token_hmac=fingerprint)
        .exclude(pk=ep.pk)
        .first()
    )
    if owner:
        # A token is not proof of installation ownership. Stop queued deliveries,
        # destroy the ciphertext and reserve the digest until the owner rebinds
        # or the original lease ends. Commit quarantine even on a 409 response.
        if owner.active:
            revoke_bindings(pk=owner.pk, state="quarantined")
            Endpoint.objects.filter(pk=owner.pk).update(token_hmac=fingerprint)
        problem = Problem("REV_CONFLICT", 409, "请重新验证安装身份")
        return envelope(request, problem.error, problem.status, True)
    try:
        cipher = Fernet(settings.PUSH_ENDPOINT_KEY)
    except (ValueError, TypeError):
        raise Problem("CHANNEL_UNAVAILABLE", 503, "登记通道暂不可用") from None
    if ep.token_hmac != fingerprint or not ep.active:
        ep.binding_rev = ep.binding_rev + 1 if ep.binding_rev else 1 + randbits(60)
        ep.token_generation += 1
    ep.token_hmac = fingerprint
    ep.revoke_hash = digest("revoke_lookup", digest("revoke", ep.id, ep.binding_rev))
    ep.token_cipher = cipher.encrypt(raw.encode()).decode()
    ep.client_build = data["client_build"]
    ep.disabled = False
    ep.active = True
    ep.state = "active"
    ep.revoked_at = None
    ep.registered_at = now()
    ep.lease_until = min(
        ep.registered_at + timedelta(days=7),
        (request.install.last_refreshed_at or request.install.created_at)
        + settings.SIMPLE_JWT["REFRESH_TOKEN_LIFETIME"],
    )
    ep.save()
    return replay_bind(
        request,
        {
            "endpoint_id": str(ep.id),
            "binding_rev": str(ep.binding_rev),
            "token_generation": str(ep.token_generation),
            "lease_until": ep.lease_until.isoformat(),
        },
    )


def unbind(request, data):
    fields(data)
    ep = endpoint(request)
    if not ep:
        missing()
    match(request, ep.binding_rev)
    if not ep.revoked_at:
        revoke_bindings(pk=ep.pk)
        ep.refresh_from_db()
    return {"revoked_at": ep.revoked_at.isoformat()}


def revoke(request, data):
    limit("offline", request.META.get("REMOTE_ADDR", ""), 30)
    fields(data, "revoke_handle binding_rev")
    handle = data["revoke_handle"]
    require(isinstance(handle, str) and len(handle) <= 128)
    rev = revision(data["binding_rev"])
    revoke_bindings(
        revoke_hash=digest("revoke_lookup", handle), binding_rev=rev, active=True
    )
    return envelope(request, {"accepted": True}, 202)


def diagnostics(request, data):
    from push_admin.models import ActiveRule

    fields(data)
    limit("diagnostics", request.install.pk, 30)
    ep = endpoint(request)
    permission = ep.permission if ep else "unknown"
    state = ep.state if ep else "unregistered"
    binding_ready = bool(ep and endpoints(request.user.pk).filter(pk=ep.pk).exists())
    channel_enabled = (
        settings.PUSH_EXTERNAL_ENABLED
        and not ActiveRule.objects.filter(
            environment=settings.PUSH_ENVIRONMENT, scope="gate:apns", enabled=False
        ).exists()
    )
    if ep and ep.disabled:
        reason, next_step = "disabled", "enable"
    elif permission in ("unknown", "notDetermined"):
        reason, next_step = "permission_pending", "request_permission"
        state = "unregistered"
    elif permission == "denied":
        reason, next_step = "permission", "settings"
    elif not binding_ready:
        expired = state == "expired" or (
            ep.active and ep.lease_until and ep.lease_until <= now()
        )
        reason, next_step = ("expired" if expired else "unregistered"), "register"
    elif not any(
        ep.capabilities.get(key) == "enabled"
        for key in ("alert", "notification_center")
    ):
        reason, next_step = "permission", "settings"
    elif not channel_enabled:
        reason, next_step = "channel_disabled", "wait"
    elif not effective(request.user.pk, endpoint=ep)["push_enabled"]:
        reason, next_step = "account_disabled", "preferences"
    else:
        reason, next_step = "none", "none"
    return {
        "permission": permission,
        "endpoint_state": state,
        "registration_rev": str(ep.registration_rev if ep else 0),
        "last_seen": ep.last_seen.isoformat() if ep else None,
        "binding_ready": binding_ready,
        "channel_enabled": channel_enabled,
        "readiness": reason == "none",
        "reason": reason,
        "next_step": next_step,
    }


def devices(request, data):
    fields(data, "", "cursor")
    rows = (
        Endpoint.objects.filter(
            user=request.user,
            session__status="active",
            session_version=F("session__session_version"),
        )
        .select_related("session__trusted_device")
        .order_by("-last_seen")
    )
    return {
        "items": [
            {
                "device_ref": str(e.pk),
                "alias": e.session.trusted_device.device_model_name or "iOS",
                "last_seen": e.last_seen.isoformat(),
                "enabled": e.active and not e.disabled and e.lease_until > now(),
                "is_current": e.session_id == request.install.pk,
                "revision": str(e.binding_rev),
            }
            for e in rows
        ]
    }


def disable(request, data, id):
    fields(data)
    ep = (
        Endpoint.objects.select_for_update()
        .filter(user=request.user, id=id, session__status="active")
        .first()
    )
    if not ep:
        missing()
    match(request, ep.binding_rev)
    ep.disabled = True
    ep.save(update_fields=["disabled"])
    revoke_bindings(pk=ep.pk, state="disabled")
    from push_core.events import frame

    ep.refresh_from_db()
    if ep.binding_rev:
        frame(request.user.pk, "endpoint.revoked", binding_rev=str(ep.binding_rev))
    return {"state": ep.state, "revoked_at": ep.revoked_at.isoformat()}


def claims(request, data):
    fields(data, "events foreground_epoch presentation")
    require(data["presentation"] in ("visible", "inbox", "banner"))
    require(isinstance(data["events"], list) and 1 <= len(data["events"]) <= 50)
    refs = {uuid(x) for x in data["events"]}
    ep = endpoint(request)
    accepted = set()
    if ep and ep.active and revision(data["foreground_epoch"]) == ep.binding_rev:
        rows = Delivery.objects.select_for_update().filter(
            endpoint=ep,
            binding_rev=ep.binding_rev,
            token_generation=ep.token_generation,
            notice_id__in=refs,
            notice__user=request.user,
            status="waiting",
            notice__intent__expires_at__gt=now(),
        )
        accepted = set(rows.values_list("notice_id", flat=True))
        rows.update(claimed_at=now(), status="claimed")
    return {
        "accepted_refs": sorted(map(str, accepted)),
        "stale_refs": sorted(map(str, refs - accepted)),
    }


def events(request, data):
    fields(data, "items")
    items = data["items"]
    require(isinstance(items, list) and 1 <= len(items) <= 100)
    ep = endpoint(request)
    accepted = 0
    for item in items:
        fields(item, "event_id ref kind at")
        require(
            item["kind"]
            in (
                "foreground_presented",
                "opened",
                "dismissed",
                "route_ok",
                "route_failed",
                "action_started",
            )
        )
        stamp = date(item["at"])
        notice = Notice.objects.filter(pk=uuid(item["ref"]), user=request.user).first()
        if notice:
            _, created = Observation.objects.get_or_create(
                event_id=uuid(item["event_id"]),
                defaults={
                    "user": request.user,
                    "endpoint": ep,
                    "notice": notice,
                    "kind": item["kind"],
                    "at": stamp,
                    "late": abs(stamp - now()) > timedelta(days=1),
                },
            )
            accepted += int(created)
    return {"accepted_count": accepted, "rejected_count": len(items) - accepted}
