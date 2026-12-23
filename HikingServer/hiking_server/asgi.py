import os

from channels.routing import ProtocolTypeRouter, URLRouter
from django.core.asgi import get_asgi_application
from django.urls import get_resolver, path

os.environ.setdefault("DJANGO_SETTINGS_MODULE", "hiking_server.settings")
django_application = get_asgi_application()
# Import the API modules during process startup, before the first client request.
_ = get_resolver().url_patterns

from map_chat.socket import SOCKET_PATH, Socket

application = ProtocolTypeRouter({
    "http": django_application,
    "websocket": URLRouter([path(SOCKET_PATH.lstrip("/"), Socket.as_asgi())]),
})
