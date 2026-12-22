from django.apps import AppConfig
from django.db.models.signals import post_save, pre_save, post_delete


def create_hiking_profile(sender, instance, created, raw, using, **kwargs):
    if created and not raw:
        from .models import HikingProfile
        HikingProfile.objects.using(using).get_or_create(user_id=instance.pk)


class HikingRoutesConfig(AppConfig):
    name = "hiking_routes"

    def ready(self):
        from django.conf import settings
        post_save.connect(create_hiking_profile, sender=settings.AUTH_USER_MODEL)
        from hiking_records.models import HikingActivity
        from .models import Destination, Route
        from .catalog_changes import remember_status, publish_change, removed
        for model in (Route, Destination):
            pre_save.connect(remember_status, sender=model)
            post_save.connect(publish_change, sender=model)
            post_delete.connect(removed, sender=model)
        from .place_index import schedule_change, remember_destination
        pre_save.connect(remember_destination, sender=Destination)
        for model in (HikingActivity, Route, Destination):
            post_save.connect(schedule_change, sender=model)
