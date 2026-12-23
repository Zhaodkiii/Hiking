import gzip
import json
from io import BytesIO
from uuid import uuid4

from django.test import SimpleTestCase
from PIL import Image

from common.exceptions import APIError
from common.oss_image import inspect_image

from .content import process_track
from .tests import FakeBucket
from .photo_assets import image_derivatives


class StoredContentTests(SimpleTestCase):
    def track(self, segments):
        activity_id = uuid4()
        payload = {
            "activity_id": str(activity_id), "schema_version": 1, "revision": 1,
            "source": "gpx_import", "segments": segments,
        }
        return BytesIO(gzip.compress(json.dumps(payload).encode("utf-8"))), activity_id

    def test_segments_do_not_link_across_a_gap(self):
        source = [
            {"id": "first", "start_reason": "imported", "points": [
                {"seq": 0, "lat": 0, "lon": 0}, {"seq": 1, "lat": 0, "lon": 0.01},
            ]},
            {"id": "second", "start_reason": "imported", "points": [
                {"seq": 0, "lat": 50, "lon": 50},
            ]},
        ]
        result = process_track(*self.track(source))
        self.assertEqual(result["place_profile"]["start"], [0, 0])
        self.assertEqual(result["place_profile"]["end"], [50, 50])
        self.assertEqual(result["place_profile"]["bounds"], [0, 0, 50, 50])
        self.assertEqual(len(result["place_profile"]["samples"]), 2)
        self.assertEqual(result["point_count"], 3)
        self.assertAlmostEqual(result["distance_m"], 1111.95, places=1)
        self.assertEqual(result["segment_lengths_m"]["second"], 0)
        self.assertIsNone(result["first_sample_at"])

    def test_invalid_coordinates_cannot_be_registered(self):
        source = [{"id": "one", "start_reason": "imported",
                   "points": [{"seq": 0, "lat": 91, "lon": 0}]}]
        with self.assertRaises(ValueError):
            process_track(*self.track(source))

    def test_photo_metadata_requires_decodable_content(self):
        data = BytesIO()
        Image.new("RGB", (13, 9), "blue").save(data, format="JPEG")
        original = data.getvalue()
        bucket = FakeBucket()
        bucket.add("test", original, "image/jpeg")
        meta = inspect_image(bucket, "test", size=len(original), mime="image/jpeg")
        self.assertEqual((meta.width, meta.height), (13, 9))
        with self.assertRaisesMessage(APIError, "FILE_VERIFICATION_FAILED"):
            inspect_image(bucket, "test", size=len(original), mime="image/png")
        with self.assertRaisesMessage(APIError, "INVALID_ROUTE_PHOTO"):
            image_derivatives(original[:-2])

    def test_transparent_pixels_never_expose_hidden_colour_in_public_jpegs(self):
        data = BytesIO()
        source = Image.new("RGBA", (8, 5), (255, 0, 0, 0))
        source.save(data, format="PNG")
        for result in image_derivatives(data.getvalue()):
            with Image.open(BytesIO(result)) as public:
                self.assertEqual(public.size, (8, 5))
                self.assertEqual(public.mode, "RGB")
                self.assertEqual(public.getpixel((0, 0)), (255, 255, 255))
                self.assertFalse(public.getexif())
