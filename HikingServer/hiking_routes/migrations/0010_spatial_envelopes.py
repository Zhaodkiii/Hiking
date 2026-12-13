from django.db import migrations


TABLES = ("hiking_destination_boundary", "hiking_routes_trackindex")


def create_indexes(apps, schema_editor):
    if schema_editor.connection.vendor != "mysql":
        return
    for table in TABLES:
        # Cartesian lon/lat bounds only. Empty tracks get a sentinel outside WGS84.
        schema_editor.execute(f"""
            ALTER TABLE {table}
            ADD COLUMN spatial_box GEOMETRY GENERATED ALWAYS AS (
                IF(min_lon IS NULL, POINT(181,91),
                   ST_MakeEnvelope(POINT(min_lon,min_lat),POINT(max_lon,max_lat)))
            ) STORED NOT NULL SRID 0,
            ADD SPATIAL INDEX spatial_bounds (spatial_box)
        """)


def drop_indexes(apps, schema_editor):
    if schema_editor.connection.vendor == "mysql":
        for table in TABLES:
            schema_editor.execute(f"ALTER TABLE {table} DROP INDEX spatial_bounds, DROP COLUMN spatial_box")


class Migration(migrations.Migration):
    dependencies = [("hiking_routes", "0009_rename_catalog_trackindex_source_hash_and_more")]
    operations = [migrations.RunPython(create_indexes, drop_indexes, atomic=False)]
