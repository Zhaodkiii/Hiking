from django.core.management.base import BaseCommand, CommandError
from django.db import transaction

from hiking_routes.geometry import Track, normalize_geometry
from hiking_routes.models import Destination, DestinationBoundary, Route, RouteVersion


class Command(BaseCommand):
    help = "Add explicitly marked S3 demonstration destinations and routes. Use only in a demo database."

    def add_arguments(self, parser):
        parser.add_argument("--demo", action="store_true")

    @transaction.atomic
    def handle(self, *args, **options):
        if not options["demo"]:
            raise CommandError("必须显式传入 --demo。轨迹仅供开发验收。")
        primary = self.destination(
            "demo-wugongshan", "武功山", [114.10, 27.42], [114.21, 27.52],
        )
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
        self.stdout.write(self.style.SUCCESS("S3 示意目录已就绪：武功山 3 条线路，另有相邻地点及途经线路。"))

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
