package cn.zhaodk.hiking.recording

import cn.zhaodk.hiking.explore.SegmentedTrack
import java.io.File
import java.util.zip.GZIPInputStream
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class TrackEngineTest {
    private val origin = 1_700_000_000_000L

    private fun point(meters: Double, sec: Int, altitude: Double? = null, accuracy: Double = 4.0) =
        Fix(
            0.0,
            Math.toDegrees(meters / 6_371_008.8),
            origin + sec * 1000L,
            accuracy,
            altitude,
            altitude?.let { 2.0 },
            speed = 1.0,
        )

    private fun FixFilter.feed(meters: Double, sec: Int, z: Double? = null) =
        ingest(point(meters, sec, z), origin + sec * 1000L)

    @Test
    fun acceptsOnlyPreciseValidChronologicalFixes() {
        val engine = FixFilter(origin)
        assertTrue(engine.ingest(point(1.0, 0, accuracy = 51.0), origin).isEmpty())
        assertTrue(engine.ingest(point(1.0, 0).copy(lat = Double.NaN), origin).isEmpty())
        assertTrue(engine.feed(1.0, -1).isEmpty())
        assertTrue(engine.ingest(point(1.0, 5), origin).isEmpty())
        assertEquals(1, engine.feed(0.0, 0).size)
        assertTrue(engine.feed(4.0, 0).isEmpty())
        assertEquals(1, engine.feed(6.0, 5).size)
        assertTrue(engine.feed(1.0, 2).isEmpty())
        assertEquals(6.0, engine.totals.meters, 1e-5)
    }

    @Test
    fun suppressSingleJumpAndRetainOrdinarySteps() {
        val engine = FixFilter(origin)
        engine.feed(0.0, 0)
        assertTrue(engine.feed(300.0, 1).isEmpty())
        assertEquals(1, engine.feed(4.0, 3).size)
        assertEquals(4.0, engine.totals.meters, 1e-5)
    }

    @Test
    fun gapDoesNotCreateMileageOrClimb() {
        val engine = FixFilter(origin)
        engine.feed(0.0, 0, 0.0)
        engine.feed(5.0, 5, 0.0)
        val resumed = engine.feed(700.0, 130, 800.0).single()
        assertEquals("signal_recovered", resumed.reason)
        assertEquals(1, resumed.segment)
        assertEquals(5.0, engine.totals.meters, 1e-5)
        assertEquals(0.0, engine.totals.ascent, 0.0)
    }

    @Test
    fun pauseKeepsTotalsAndStartsFreshSegment() {
        val first = FixFilter(origin)
        first.feed(0.0, 0, 0.0)
        first.feed(10.0, 10, 5.0)
        val second = FixFilter(origin + 20000, 1, first.totals, "resume")
        assertEquals(1, second.feed(800.0, 20, 550.0).single().segment)
        second.feed(805.0, 25, 550.0)
        assertEquals(15.0, second.totals.meters, .001)
        assertEquals(15.0, second.totals.moving, .001)
        assertEquals(5.0, second.totals.ascent, .001)
    }

    @Test
    fun gradualAscentAndAltitudeDiscontinuity() {
        val metrics = TrackMetrics()
        for (i in 0..30) metrics.add(TrackPoint(0, point(i.toDouble(), i, 100.0 + i), "start"))
        assertEquals(30.0, metrics.totals.ascent, .01)
        metrics.add(TrackPoint(0, point(31.0, 31, 700.0), "start"))
        assertEquals(30.0, metrics.totals.ascent, .01)
    }

    @Test
    fun thresholdForPhotoIsIndependentOfRecording() {
        val fix = point(0.0, 0, accuracy = 90.0)
        assertTrue(FixFilter(origin).ingest(fix, origin).isEmpty())
        assertNotNull(fix.validForMarker(origin + 5000))
        assertNull(fix.validForMarker(origin + 5001))
        assertNull(fix.copy(accuracy = 101.0).validForMarker(origin))
    }

    @Test
    fun deviationNeedsArrivalAndSustainedEvidence() {
        val route =
            listOf(TrackPoint(0, point(0.0, 0), "start"), TrackPoint(0, point(100.0, 1), "start"))
        val monitor = Deviation(route)
        fun update(distance: Double, sec: Int) {
            val p = point(distance, sec)
            monitor.observe(p, p.time)
        }
        update(500.0, 1)
        assertTrue(monitor.status.startsWith("距线路"))
        update(25.0, 2)
        assertEquals("在线路上", monitor.status)
        update(190.0, 3)
        update(195.0, 7)
        assertEquals("在线路上", monitor.status)
        update(190.0, 11)
        assertTrue(monitor.status.startsWith("已偏离"))
        update(80.0, 14)
        assertTrue(monitor.status.startsWith("已偏离"))
        update(70.0, 18)
        assertEquals("在线路上", monitor.status)
    }

    @Test
    fun segmentedReferenceDoesNotConnectSeparateTrails() {
        val source =
            SegmentedTrack(listOf(listOf(0.0 to 0.0, 0.0 to 0.01), listOf(0.0 to 1.0, 0.0 to 1.01)))
        val points = source.asReference()
        assertEquals(source.segments, points.lines())
        val replay = ReplayPath(points)
        assertEquals(2223.9, replay.length, .5)
        assertEquals(2, replay.edges.size)
        assertEquals(0.0, replay.progress(0.0), .0001)
        assertEquals(1.0, replay.progress(replay.walk), .0001)
    }

    @Test
    fun replayCueAndPlayheadRoundTripEvenWithSummit() {
        val points =
            (0..50).map { i ->
                TrackPoint(0, point(i * 20.0, i * 5, 500.0 - kotlin.math.abs(25 - i) * 2), "start")
            }
        val replay = ReplayPath(points)
        assertNotNull(replay.summit)
        for (i in 0..100) {
            val f = i / 100.0
            assertEquals(f, replay.progress(replay.cue(f)), .00001)
        }
        assertEquals(
            0.5,
            replay.fraction(Mark(title = "Peak", segment = 0, offsetMm = 500000))!!,
            .0001,
        )
        assertNull(replay.fraction(Mark(title = "Far", lat = 20.0, lon = 20.0)))
        assertNull(replay.fraction(Mark(title = "No location")))
    }

    @Test
    fun compatibleGzipEnvelopeAndSequenceReset() {
        val points =
            listOf(
                TrackPoint(0, point(0.0, 1), "start"),
                TrackPoint(0, point(4.0, 4, 22.0), "start"),
                TrackPoint(1, point(600.0, 600, 11.0), "resume"),
            )
        val hike = Hike(owner = "test", points = points)
        val file = File.createTempFile("hike", ".gz")
        try {
            TrackFiles.gzip(hike, file)
            val data =
                JSONObject(
                    GZIPInputStream(file.inputStream()).bufferedReader().use { it.readText() }
                )
            assertEquals("WGS84", data.getString("coordinate_system"))
            assertEquals(1, data.getInt("schema_version"))
            assertEquals("phone_gps", data.getString("source"))
            assertEquals(hike.id, data.getString("activity_id"))
            val segments = data.getJSONArray("segments")
            assertEquals(2, segments.length())
            val first = segments.getJSONObject(0).getJSONArray("points")
            assertFalse(first.getJSONObject(0).has("altitude_m"))
            assertEquals(1, first.getJSONObject(1).getInt("seq"))
            assertEquals(22.0, first.getJSONObject(1).getDouble("altitude_m"), 0.0)
            assertEquals(
                0,
                segments.getJSONObject(1).getJSONArray("points").getJSONObject(0).getInt("seq"),
            )
            assertEquals("resume", segments.getJSONObject(1).getString("start_reason"))
        } finally {
            file.delete()
        }
    }
}
