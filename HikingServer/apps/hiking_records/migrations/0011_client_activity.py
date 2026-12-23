from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [
        ("hiking_records", "0010_limit_final_key"),
        ("hiking_routes", "0021_direct_publication"),
    ]
    operations = [
        migrations.DeleteModel(name="PendingActivitySnapshot"),
        migrations.DeleteModel(name="HikingPhotoAsset"),
        migrations.RemoveField(model_name="hikinguploadsession", name="generation"),
        migrations.RemoveField(model_name="hikinguploadsession", name="verification_token"),
        migrations.RemoveField(model_name="hikinguploadsession", name="verification_due"),
        migrations.RemoveField(model_name="hikinguploadsession", name="verification_error"),
        migrations.RemoveField(model_name="hikinguploadsession", name="verification_expires_at"),
        migrations.AlterField(
            model_name="hikinguploadsession", name="size_bytes", field=models.PositiveBigIntegerField(),
        ),
    ]
