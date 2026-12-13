import os
from django.core.asgi import get_asgi_application
from django.urls import path
from channels.routing import ProtocolTypeRouter, URLRouter

os.environ.setdefault("DJANGO_SETTINGS_MODULE", "hiking_server.settings")
django_application = get_asgi_application()

from map_chat.socket import SOCKET_PATH, Socket

application = ProtocolTypeRouter({
    "http": django_application,
    "websocket": URLRouter([path(SOCKET_PATH.lstrip("/"), Socket.as_asgi())]),
})
