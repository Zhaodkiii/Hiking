import django.db.models.deletion
from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("hiking_routes", "0012_waiting_source")]

    operations = [
        migrations.AlterField(
            model_name="routeversion",
            name="primary_destination",
            field=models.ForeignKey(null=True, on_delete=django.db.models.deletion.PROTECT,
                                    related_name="+", to="hiking_routes.destination"),
        ),
    ]
