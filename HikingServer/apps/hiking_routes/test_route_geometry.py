from django.test import SimpleTestCase

from common.exceptions import APIError

from .geometry import Track, normalize_geometry
from .services import PreviewBoundary, needs_review


class RouteGeometryTests(SimpleTestCase):
    def test_crossing_counts_inner_hole_but_not_as_covered_mileage(self):
        geometry = normalize_geometry({
            "type": "Polygon",
            "coordinates": [
                [[0, 0], [0.04, 0], [0.04, 0.04], [0, 0.04]],
                [[0.01, 0.01], [0.03, 0.01], [0.03, 0.03], [0.01, 0.03]],
            ],
        })
        boundary = PreviewBoundary(geometry, "verified")
        crossing = Track([[[-0.02, 0.02], [0.06, 0.02]]]).evidence(boundary)
        self.assertTrue(crossing["hit"])
        self.assertFalse(crossing["start_hit"])
        self.assertFalse(crossing["end_hit"])
        self.assertAlmostEqual(crossing["coverage_ratio"], 0.25, places=5)
        self.assertTrue(needs_review(crossing))
        gap = Track([[[-0.02, 0.02], [-0.01, 0.02]], [[0.05, 0.02], [0.06, 0.02]]]).evidence(boundary)
        self.assertFalse(gap["hit"])

    def test_self_intersection_identifies_two_conflicting_edges(self):
        with self.assertRaises(APIError) as caught:
            normalize_geometry({
                "type": "Polygon",
                "coordinates": [[[0, 0], [1, 1], [0, 1], [1, 0]]],
            })
        self.assertEqual(caught.exception.status_code, 422)
        self.assertEqual({edge["edge_index"] for edge in caught.exception.details["edges"]}, {0, 2})
