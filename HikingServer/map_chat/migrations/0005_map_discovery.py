from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("map_chat", "0004_team_schedule")]
    operations = [
        migrations.AddField("trailteam", "map_consent", models.UUIDField(null=True, db_index=True)),
        migrations.AddField("trailrequest", "via_map", models.BooleanField(default=False)),
    ]
