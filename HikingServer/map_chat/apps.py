from django.apps import AppConfig


class MapChatConfig(AppConfig):
    name = "map_chat"
    default_auto_field = "django.db.models.BigAutoField"

    def ready(self):
        from . import lifecycle  # noqa: F401
