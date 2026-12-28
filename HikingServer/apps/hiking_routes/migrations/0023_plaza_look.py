from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("hiking_routes", "0022_retire_upload_jobs")]
    operations = [
        migrations.AddField(model_name="hikingprofile", name="plaza_look",
                            field=models.JSONField(blank=True, default=dict)),
    ]
