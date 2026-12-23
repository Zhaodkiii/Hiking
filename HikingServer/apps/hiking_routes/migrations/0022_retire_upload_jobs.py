from django.db import migrations


def retire(apps, schema_editor):
    schedules = apps.get_model("django_celery_beat", "PeriodicTask")
    schedules.objects.using(schema_editor.connection.alias).filter(
        task__in=("hiking_routes.tasks.recover_publications",
                  "hiking_routes.tasks.clean_deleted_activity_media")
    ).delete()


class Migration(migrations.Migration):
    dependencies = [
        ("hiking_routes", "0021_direct_publication"),
        ("django_celery_beat", "0001_initial"),
    ]
    operations = [migrations.RunPython(retire, migrations.RunPython.noop)]
