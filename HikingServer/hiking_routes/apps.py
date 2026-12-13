from django.apps import AppConfig
from django.db.models.signals import post_save, pre_save


class HikingRoutesConfig(AppConfig):
    name = "hiking_routes"

    def ready(self):
        from hiking_records.models import HikingActivity
        from .models import Destination, Route
        from .place_index import schedule_change, remember_destination
        pre_save.connect(remember_destination, sender=Destination)
        for model in (HikingActivity, Route, Destination):
            post_save.connect(schedule_change, sender=model)
