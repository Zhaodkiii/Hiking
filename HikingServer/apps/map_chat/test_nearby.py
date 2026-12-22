from django.core import signing
from django.test import TestCase

from hiking_routes.models import Destination, DestinationBoundary

from .test_chat import Base


class NearbyRoomTests(Base, TestCase):
    def place(self, name, west, east, *, quality="verified", hole=False):
        dest = Destination.objects.create(name=name, region_code="CN", status="published")
        rings = [[[west, 29], [east, 29], [east, 31], [west, 31], [west, 29]]]
        if hole:
            rings.append([[109.99, 29.99], [110.01, 29.99], [110.01, 30.01],
                          [109.99, 30.01], [109.99, 29.99]])
        dest.active_boundary = DestinationBoundary.objects.create(
            destination=dest, revision=1, quality=quality, reason="test",
            geometry={"type": "Polygon", "coordinates": rings},
        )
        dest.save()
        return dest

    def test_overlapping_verified_then_by_boundary_with_hole_and_center_fallback(self):
        self.login(None)
        self.place("山", 109, 111)
        self.place("山脊", 109.95, 110.05)
        self.place("外部", 110.005, 110.7)
        self.place("内孔", 109, 111, hole=True)
        self.place("未核验", 109.98, 110.02, quality="approximate")
        self.place("远处", 110.3, 111)
        Destination.objects.create(name="只有中心", region_code="CN", status="published",
                                   center_lon=110.03, center_lat=30)
        Destination.objects.create(name="未发布", region_code="CN", status="draft",
                                   center_lon=110, center_lat=30)
        items = self.call("rooms/?near=110,30,10")["items"]
        self.assertEqual([x["title"] for x in items], ["山脊", "山", "外部", "内孔", "未核验", "只有中心"])
        self.assertEqual([x["match"] for x in items], ["inside"] * 2 + ["nearby"] * 4)
        self.assertAlmostEqual(items[2]["distance_m"], 481.5, delta=1)
        self.assertAlmostEqual(items[3]["distance_m"], 963, delta=1)
        self.assertNotIn("boundary_revision", items[4])
        self.assertNotIn("distance_m", items[-1])
        self.assertFalse(any("preview" in x for x in items))

    def test_accuracy_and_edge_never_promote_ambiguous_location(self):
        self.place("范围", 110, 111)
        for query, expected in (("110,30,1", "nearby"), ("110.0005,30,50", "nearby"),
                                ("110.0005,30,10", "inside"), ("109.9995,30,10", "nearby")):
            with self.subTest(query=query):
                rows = self.call("rooms/?near=" + query)["items"]
                self.assertEqual(rows[0]["match"], expected)

    def test_invalid_query_and_cursor_not_interchangeable(self):
        for query in ("110,30", "nan,30,10", "110,91,10", "181,30,1", "1,2,-3", "1,2,inf",
                      "110,30,10&q=山", "110,30,5&near=110,30,5"):
            self.call("rooms/?near=" + query, status=400)
        self.place("第一", 110, 111)
        self.place("第二", 110.01, 111)
        query = "110.1234,30.0123,10"
        path = "rooms/?near=" + query + "&limit=1"
        data = self.call(path)
        cursor = data["next_cursor"]
        self.assertNotIn(query, str(signing.loads(cursor, salt="im.page")))
        next_page = self.call(path + "&cursor=" + cursor)
        self.assertNotEqual(next_page["items"][0]["room_id"], data["items"][0]["room_id"])
        self.call("rooms/?near=110,30,5&limit=1&cursor=" + cursor, status=410)
