import sys

from django.apps import AppConfig
from django.core.checks import register


class MapChatConfig(AppConfig):
    name = "map_chat"
    default_auto_field = "django.db.models.BigAutoField"

    def ready(self):
        from . import lifecycle  # noqa: F401

        # Defer database access until runserver checks. Never block migrate or test setup.
        if sys.argv[1:2] == ["runserver"]:
            from .schema_checks import check_dev_server

            register(check_dev_server)
