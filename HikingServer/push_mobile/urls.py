from django.urls import path

from . import actions, devices, inbox, preferences
from .http import Mobile, PublicRevoke


def route(pattern, name, **handlers):
    cls = PublicRevoke if name == "revoke" else Mobile
    return path(
        pattern,
        cls.as_view(
            handlers=handlers,
            http_method_names=[k.lower() for k in handlers] + ["options"],
        ),
        name="notifications-" + name,
    )


urlpatterns = [
    route("endpoints/current/", "current", PUT=devices.bind, DELETE=devices.unbind),
    route("endpoints/current/permission/", "permission", PATCH=devices.permission),
    route("endpoints/revoke/", "revoke", POST=devices.revoke),
    route("diagnostics/", "diagnostics", GET=devices.diagnostics),
    route("claims/", "claims", POST=devices.claims),
    route("counters/", "counters", GET=inbox.summary),
    route("resolve/", "resolve", POST=actions.resolve),
    route("events/", "events", POST=devices.events),
    route("sync/", "sync", POST=inbox.sync),
    route("items/<uuid:id>/", "detail", GET=inbox.detail),
    route("read/", "read", POST=inbox.read),
    route("items/<uuid:id>/visibility/", "visibility", POST=inbox.visibility),
    route(
        "preferences/", "preferences", GET=preferences.current, PATCH=preferences.update
    ),
    route("rooms/<uuid:id>/policy/", "room-policy", PUT=preferences.room_policy),
    route("actions/", "actions", POST=actions.action),
    route("actions/<uuid:id>/", "receipt", GET=actions.status),
    route("devices/", "devices", GET=devices.devices),
    route("devices/<uuid:id>/", "disable", DELETE=devices.disable),
    route("consents/<str:topic>/", "consents", PUT=preferences.consent),
    route("reminders/", "reminders", GET=actions.reminders),
]
