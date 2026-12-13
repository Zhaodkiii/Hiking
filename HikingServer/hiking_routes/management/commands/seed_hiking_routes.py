import json
from pathlib import Path

from django.core.management.base import BaseCommand, CommandError
from django.db import transaction

from hiking_routes.geometry import Track, normalize_geometry
from hiking_routes.guide import GuideInput
from hiking_routes.models import Destination, DestinationBoundary, Route, RouteVersion


class Command(BaseCommand):
    help = "Add explicitly marked S3 demonstration destinations and routes. Use only in a demo database."

    def add_arguments(self, parser):
        parser.add_argument("--demo", action="store_true")
        parser.add_argument("--with-guide", action="store_true", help="为未编辑的武功山演示地点补充示意导览")

    @transaction.atomic
    def handle(self, *args, **options):
        if not options["demo"]:
            raise CommandError("必须显式传入 --demo。轨迹仅供开发验收。")
        primary = self.wugongshan()
        neighbor = self.destination(
            "demo-neighbor", "相邻地点（演示）", [114.06, 27.42], [114.10, 27.52],
        )
        self.route(primary, "demo-loop", "草甸环线（演示）", "easy", 6000, 160,
                   [[114.14, 27.45], [114.16, 27.45], [114.16, 27.465], [114.14, 27.45]], "loop")
        self.route(primary, "demo-summit", "金顶往返（演示）", "moderate", 13200, 540,
                   [[114.125, 27.435], [114.15, 27.456], [114.18, 27.48], [114.15, 27.456], [114.125, 27.435]],
                   "out_and_back")
        self.route(primary, "demo-ridge", "山脊穿越（演示）", "hard", 22800, 960,
                   [[114.095, 27.427], [114.12, 27.448], [114.17, 27.48], [114.22, 27.527]], "point_to_point")
        self.route(neighbor, "demo-crossing", "相邻区域途经线（演示）", "moderate", 14400, 420,
                   [[114.08, 27.46], [114.12, 27.46], [114.133, 27.465], [114.08, 27.47]], "loop")
        if options["with_guide"] and primary.revision == 1 and not primary.guide and primary.draft is None:
            self.add_guide(primary)
        self.stdout.write(self.style.SUCCESS("S3 示意目录已就绪：武功山 3 条线路，另有相邻地点及途经线路。"))

    def add_guide(self, destination):
        base = "https://upload.wikimedia.org/wikipedia/commons/"
        photos = [
            base + "7/7e/Wugong_Mountains%2C_17_June_2018%2C_Picture8.jpg",
            base + "3/33/Wugong_Mountains%2C_17_June_2018%2C_Picture2.jpg",
            base + "b/ba/Wugongshan.jpg",
        ]
        routes = {key: str(uuid) for key, uuid in Route.objects.filter(
            destination=destination, seed_key__isnull=False
        ).values_list("seed_key", "uuid")}
        guide = GuideInput(data={
            "highest_elevation_m": 1918,
            "photos": photos,
            "sights": [
                {"name": "金顶", "description": "沿山脊登顶，远眺群峰。", "photo_url": photos[1],
                 "lon": 114.18, "lat": 27.48, "route_ids": [routes["demo-summit"]]},
                {"name": "高山草甸", "description": "连绵的草坡随季节变换颜色。", "photo_url": photos[0],
                 "lon": 114.16, "lat": 27.465, "route_ids": [routes["demo-loop"], routes["demo-ridge"]]},
                {"name": "观景台", "photo_url": photos[2], "lon": 114.17, "lat": 27.48,
                 "route_ids": [routes["demo-ridge"]]},
            ],
            "services": [
                {"name": "游客中心", "description": "入口咨询与寄存", "lon": 114.125, "lat": 27.435},
                {"name": "补给点", "description": "饮用水与简餐", "lon": 114.15, "lat": 27.456},
            ],
            "transport": "萍乡北站换乘景区专线，班次以车站当日公告为准。",
            "season": "初夏看绿草，深秋看金色草甸。",
            "best_months": [5, 6, 9, 10, 11],
            "updates": [{"date": "2026-12-12", "title": "演示地点说明",
                         "body": "本页线路、点位和出行信息仅用于功能验收，不能用于实际导航。"}],
        })
        guide.is_valid(raise_exception=True)
        destination.guide = guide.validated_data
        destination.save(update_fields=["guide", "updated_at"])

    def wugongshan(self):
        feature = json.loads((Path(__file__).resolve().parents[2] / "data/wugongshan.geojson").read_text())
        geometry = normalize_geometry(feature["geometry"])
        source = feature["properties"]["source"]
        values = {
            "center_lon": 114.155, "center_lat": 27.47,
            "summary": "武功山大区域近似范围，含明月山。非景区规划红线，演示线路不可用于导航。© OpenStreetMap contributors",
        }
        place, created = Destination.objects.select_for_update().get_or_create(
            seed_key="demo-wugongshan",
            defaults=dict(name="武功山", region_code="CN-JX-PX", status=Destination.Status.PUBLISHED,
                          revision=1, **values),
        )
        data = dict(geometry=geometry, quality="approximate", source_kind="osm", source_ref=source,
                    reason="武功山大区域展示，OSM way 651493710，未经景区核验")
        if created:
            place.active_boundary = DestinationBoundary.objects.create(destination=place, revision=1, **data)
            place.save(update_fields=["active_boundary", "updated_at"])
            return place

        # Upgrade only the untouched demo. Reuse its ID so the demo routes keep their references.
        old = place.active_boundary
        if (place.revision != 1 or place.draft_revision or place.draft is not None or
                place.status != Destination.Status.PUBLISHED or not old or old.source_kind != "demo" or
                old.revision != 1 or old.quality != "approximate" or place.boundaries.count() != 1 or
                old.geometry != {"type": "MultiPolygon", "coordinates": [[[
                    [114.1, 27.42], [114.21, 27.42], [114.21, 27.52], [114.1, 27.52], [114.1, 27.42]
                ]]]} or RouteVersion.objects.filter(assignment_boundary=old, demo=False).exists()):
            return place
        DestinationBoundary.objects.filter(pk=old.pk).update(revision=2, **data)
        place.revision = 2
        place.summary = values["summary"]
        place.save(update_fields=["revision", "summary", "updated_at"])
        place.refresh_from_db()
        return place

    def destination(self, key, name, corner_a, corner_b):
        a_lon, a_lat = corner_a
        b_lon, b_lat = corner_b
        destination, created = Destination.objects.get_or_create(
            seed_key=key, defaults={
                "name": name, "region_code": "CN-JX-PX", "summary": "开发验收用示意范围与线路，不能据此导航。",
                "center_lon": (a_lon + b_lon) / 2, "center_lat": (a_lat + b_lat) / 2,
                "status": Destination.Status.PUBLISHED, "revision": 1,
            },
        )
        if created:
            destination.active_boundary = DestinationBoundary.objects.create(
                destination=destination, revision=1,
                geometry=normalize_geometry({"type": "Polygon", "coordinates": [[
                    [a_lon, a_lat], [b_lon, a_lat], [b_lon, b_lat], [a_lon, b_lat], [a_lon, a_lat],
                ]]}),
                quality="approximate", source_kind="demo", reason="S3 验收示意范围",
            )
            destination.save(update_fields=["active_boundary", "updated_at"])
        return destination

    def route(self, destination, key, title, difficulty, seconds, ascent, line, route_type):
        route, created = Route.objects.get_or_create(seed_key=key, defaults={"destination": destination})
        if not created:
            return
        route.published_version = RouteVersion.objects.create(
            route=route, version_no=1, title=title, difficulty=difficulty, estimated_duration_s=seconds,
            ascent_m=ascent, route_type=route_type, demo=True,
            description="S3 功能验收用示意轨迹，不能据此导航。",
            distance_m=round(Track([line]).total_m), geometry={"type": "MultiLineString", "coordinates": [line]},
            primary_destination=destination, assignment_boundary=destination.active_boundary,
            assignment_origin="manual", assignment_note="S3 验收示意归属",
        )
        route.status = Route.Status.PUBLISHED
        route.save(update_fields=["published_version", "status", "updated_at"])
