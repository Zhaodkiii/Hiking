from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("hiking_routes", "0005_moderate_route_withdrawal")]

    operations = [
        migrations.AddField(
            model_name="routeversion",
            name="elevation_profile",
            field=models.JSONField(default=list, blank=True),
        ),
    ]
