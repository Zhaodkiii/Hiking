package cn.zhaodk.hiking.recording

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class PhotoEditTest {
    @Test
    fun cropAcceptsDragInEitherDirection() {
        val first = UnitPoint(.1f, .2f)
        val last = UnitPoint(.9f, .5f)
        val forward = PhotoEdit(EditKind.Crop, listOf(first, last))
        val reverse = PhotoEdit(EditKind.Crop, listOf(last, first))
        assertEquals(forward.region(), reverse.region())
        assertArrayEquals(intArrayOf(120, 180, 1080, 450), forward.region().pixels(1200, 900))
    }

    @Test
    fun smallAndBorderCropsAlwaysHaveOnePixel() {
        assertArrayEquals(intArrayOf(0, 0, 1, 1), BoxRegion(.1f, .1f, .2f, .2f).pixels(1, 1))
        assertArrayEquals(intArrayOf(99, 49, 100, 50), BoxRegion(1f, 1f, 1f, 1f).pixels(100, 50))
    }

    @Test
    fun everyLayerRoundTripsWithColorAndText() {
        EditKind.entries.forEach { kind ->
            val input =
                PhotoEdit(
                    kind,
                    listOf(UnitPoint(.20f, .32f), UnitPoint(.73f, .91f)),
                    0xffc84c24.toInt(),
                    .014f,
                    "分岔口 ↗",
                )
            val data = JSONObject(input.encoded().toString())
            assertEquals(input, PhotoEdit.read(data))
        }
    }

    @Test
    fun unsupportedOrMalformedChangesAreRejected() {
        val invalid = PhotoEdit(EditKind.Arrow, listOf(UnitPoint(1.2f, 0f)))
        assertTrue(runCatching { PhotoEdit.read(invalid.encoded()) }.isFailure)
        assertTrue(runCatching { PhotoEdit.read(PhotoEdit(EditKind.Box).encoded()) }.isFailure)
        val rotation = PhotoEdit(EditKind.Rotate)
        assertEquals(rotation, PhotoEdit.read(rotation.encoded()))
    }

    @Test
    fun captureUsesOnlyTheCurrentPersistedSegment() {
        val a = Fix(0.0, 0.0, 1000)
        val b = Fix(0.0, .0001, 2000)
        val c = Fix(1.0, 1.0, 50000)
        val d = Fix(1.0, 1.0001, 51000)
        val hike =
            Hike(
                owner = "fixture",
                points =
                    listOf(
                        TrackPoint(0, a, "start"),
                        TrackPoint(0, b, "start"),
                        TrackPoint(1, c, "resume"),
                        TrackPoint(1, d, "resume"),
                    ),
            )
        val (segment, mm) = requireNotNull(hike.shutterPosition())
        assertEquals(1, segment)
        assertEquals(c.meters(d), mm / 1000.0, .001)
        assertNull(hike.copy(points = emptyList()).shutterPosition())
    }

    @Test
    fun shutterNeverAttachesStaleOrPausedLocations() {
        val a = Fix(30.0, 110.0, 1_000, 5.0)
        val b = Fix(30.0001, 110.0, 2_000, 5.0)
        val hike =
            Hike(
                owner = "fixture",
                points = listOf(TrackPoint(3, a, "start"), TrackPoint(3, b, "start")),
            )
        val shot = hike.captureAt(2_500, b)
        assertEquals(3, shot.segment)
        assertEquals(2_500, shot.time)
        assertEquals(a.meters(b), requireNotNull(shot.offsetMm) / 1_000.0, .001)
        assertNull(hike.captureAt(7_001, b).segment)
        assertNull(hike.captureAt(2_500, b.copy(lat = 30.1)).offsetMm)
        assertNull(hike.captureAt(2_500, null).offsetMm)
        assertNull(hike.copy(pauseReason = "pause").captureAt(2_500, b).segment)
        assertNull(hike.copy(end = 2_499).captureAt(2_500, b).segment)
    }

    @Test
    fun capturesAreIndependentAndOlderWaypointsRemainReadable() {
        val legacy = Mark(title = "trail", time = 1500, segment = 0, offsetMm = 1200)
        assertEquals(ShotCapture(1500, 0, 1200), legacy.capture(0))
        val list = listOf(ShotCapture(1550, 0, 1234), ShotCapture(1590), ShotCapture(5350, 1, 45))
        val waypoint = legacy.copy(captures = list)
        list.forEachIndexed { i, capture -> assertEquals(capture, waypoint.capture(i)) }
    }
}
