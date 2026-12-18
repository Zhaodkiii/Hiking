from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("map_chat", "0003_trailteam_attendance")]
    operations = [
        migrations.RemoveField("trailteam", "source_uuid"),
        migrations.AddField("trailteam", "day", models.DateField(null=True)),
        migrations.AddField("trailteam", "departure", models.TimeField(null=True)),
        migrations.AddField("trailrequest", "public", models.BooleanField(default=False)),
    ]
