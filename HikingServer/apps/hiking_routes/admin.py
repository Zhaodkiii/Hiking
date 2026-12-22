from django.contrib import admin

from .models import DestinationRegionGrant


@admin.register(DestinationRegionGrant)
class DestinationRegionGrantAdmin(admin.ModelAdmin):
    list_display = ("operator", "region_code")
    list_filter = ("region_code",)
    raw_id_fields = ("operator",)
