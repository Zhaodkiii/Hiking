from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [
        ("hiking_routes", "0020_direct_upload_tasks"),
        ("hiking_records", "0010_limit_final_key"),
    ]
    operations = [
        migrations.DeleteModel("RouteFileOperation"),
        migrations.DeleteModel("RoutePublicationRequest"),
        migrations.DeleteModel("RoutePublicationJob"),
        migrations.DeleteModel("UserRoutePreview"),
        migrations.AddField(
            model_name="routeversion", name="source_activity",
            field=models.ForeignKey("hiking_records.HikingActivity", null=True, related_name="+", on_delete=models.SET_NULL),
        ),
        migrations.AddField(
            model_name="routeversion", name="source_trim",
            field=models.JSONField(default=list, blank=True),
        ),
        migrations.AlterField(
            model_name="routeversionfile", name="size",
            field=models.PositiveBigIntegerField(),
        ),
    ]
