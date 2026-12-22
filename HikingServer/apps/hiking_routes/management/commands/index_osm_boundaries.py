"""Build a read-only, replaceable regional catalog from a local Geofabrik extract."""
import os
import sqlite3
import tempfile
from pathlib import Path

from django.core.management.base import BaseCommand, CommandError
from shapely.errors import GEOSException
from shapely import from_geojson, to_geojson

from hiking_routes.osm import catalog_dir, category, compact


class Command(BaseCommand):
    help = "索引一个省的 OSM 闭合面，按地区原子替换；无需连接业务数据库"

    def add_arguments(self, parser):
        parser.add_argument("pbf", type=Path)
        parser.add_argument("--province", required=True, help="例如 安徽省")

    def handle(self, pbf, province, **kwargs):
        try:
            import osmium
        except ImportError as exc:
            raise CommandError("请先安装 requirements-osm.txt") from exc
        if not pbf.is_file() or not province.isalpha() or len(province) > 24:
            raise CommandError("请检查省名与 PBF 文件")
        folder = catalog_dir()
        folder.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=folder, delete=False) as tmp:
            name = tmp.name
        db = sqlite3.connect(name)
        count = skipped = 0
        try:
            db.execute("CREATE TABLE areas (id TEXT PRIMARY KEY, name TEXT, kind TEXT, terms TEXT, geometry TEXT, date TEXT)")
            factory = osmium.geom.GeoJSONFactory()
            with osmium.io.Reader(str(pbf)) as reader:
                date = (reader.header().get("osmosis_replication_timestamp") or "")[:10]
            stream = osmium.FileProcessor(str(pbf)).with_areas().with_filter(
                osmium.filter.EntityFilter(osmium.osm.AREA))
            for obj in stream:
                tags = obj.tags
                title = tags.get("name:zh") or tags.get("name")
                if not title:
                    continue
                kind = next((category(tags[k]) for k in ("boundary", "leisure", "tourism", "natural", "landuse", "place")
                             if k in tags and category(tags[k])), None)
                if not kind:
                    continue
                key = ("way/" if obj.from_way() else "relation/") + str(obj.orig_id())
                try:
                    poly = compact(from_geojson(factory.create_multipolygon(obj)))
                    if poly is None:
                        skipped += 1
                        continue
                except (RuntimeError, ValueError, GEOSException):
                    skipped += 1
                    continue
                terms = " ".join(tags.get(k, "") for k in ("name", "name:zh", "alt_name", "short_name", "name:en"))
                db.execute("INSERT INTO areas VALUES (?,?,?,?,?,?)", (key, title, kind, terms, to_geojson(poly), date))
                count += 1
            if not count:
                raise CommandError("没有可用边界，保留原索引")
            db.commit()
            db.close()
            os.replace(name, folder / (province + ".sqlite3"))
        finally:
            db.close()
            Path(name).unlink(missing_ok=True)
        self.stdout.write(f"{province} 已收录 {count} 个范围，跳过 {skipped} 个无效或过于复杂的面")
