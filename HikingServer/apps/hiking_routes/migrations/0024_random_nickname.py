from django.db import migrations, models

from hiking_routes.nicknames import random_nickname


class Migration(migrations.Migration):
    dependencies = [("hiking_routes", "0023_plaza_look")]
    operations = [
        migrations.AlterField(
            model_name="hikingprofile",
            name="nickname",
            field=models.CharField(default=random_nickname, max_length=24),
        ),
    ]
