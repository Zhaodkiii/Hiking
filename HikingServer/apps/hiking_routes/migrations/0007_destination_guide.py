from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("hiking_routes", "0006_route_version_elevation_profile")]

    operations = [
        migrations.AddField(
            model_name="destination",
            name="guide",
            field=models.JSONField(default=dict, blank=True),
        ),
    ]
