package cn.zhaodk.hiking.recording

import cn.zhaodk.hiking.explore.MapPin
import cn.zhaodk.hiking.explore.SegmentedTrack
import java.time.Instant
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class RecordingParityTest {
    @Test
    fun scaleUsesReadableNumbersAndNeverOverrunsBar() {
        for ((raw, rounded) in
            listOf(
                0.0 to 0.0,
                .7 to .5,
                13.2 to 10.0,
                80.0 to 50.0,
                201.0 to 200.0,
                2000.0 to 2000.0,
            )) assertEquals(rounded, scaleMeters(raw), .000001)
        assertEquals(0.0, scaleMeters(Double.NaN), 0.0)
    }

    @Test
    fun shutterIsLogarithmicAndRespectsSensorLimits() {
        val range = 10_000L..1_000_000_000L
        assertEquals(range.first, shutterAt(range, -1f))
        assertEquals(range.last, shutterAt(range, 2f))
        assertEquals(3_162_278L, shutterAt(range, .5f))
        val steps = (0..20).map { shutterAt(range, it / 20f) }
        assertTrue(steps.zipWithNext().all { (a, b) -> a < b })
    }

    @Test
    fun manualWhiteBalanceStaysWithinBounds() {
        assertEquals(temperatureGains(2500), temperatureGains(1))
        assertEquals(temperatureGains(9000), temperatureGains(12000))
        for (i in 2500..9000 step 200) {
            val (r, b) = temperatureGains(i)
            assertTrue(r in 1f..4f && b in 1f..4f)
        }
    }

    @Test
    fun commentsKeepOnlyCurrentChannelAndVisibleMessages() {
        fun row(id: String, body: String, kind: String = "text") =
            JSONObject().put("room_id", id).put("kind", kind).put("body", body)
        val rows =
            (1..7).map { row("team", it.toString()) } +
                listOf(
                    row("place", "other"),
                    row("team", "deleted", "withdrawn"),
                    row("team", "gone", "revoked"),
                    row("team", "  "),
                )
        assertEquals(
            listOf("3", "4", "5", "6", "7"),
            recordingComments(rows, "team", 20).map { it.getString("body") },
        )
        assertTrue(recordingComments(rows, "team", 0).isEmpty())
        assertEquals("other", recordingComments(rows, "place", 2).single().getString("body"))
    }

    @Test
    fun noAutomaticEntryToInactiveOrHiddenTeams() {
        fun item(id: String) =
            JSONObject().put("title", id).put("room_id", "r-$id").put("plan_id", id)
        val result =
            recordingTeams(
                listOf(
                    item("a"),
                    item("b").put("map_visible", false),
                    item("c").put("map_enabled", false),
                    item("d").put("lifecycle", "ended"),
                )
            )
        assertEquals("r-a", result.single().id)
    }

    @Test
    fun expiredOrInvalidTeamLocationsNeverAppear() {
        val now = 1700000000000L
        fun marker(id: String, lat: Double, expiry: Long) =
            JSONObject()
                .put("point", JSONObject().put("lat", lat).put("lon", 120.1))
                .put("expires_at", Instant.ofEpochMilli(expiry).toString())
                .put("session_id", id)
        val rows =
            listOf(
                marker("expired", 31.0, now),
                marker("bad", 91.0, now + 1000),
                marker("visible", 30.5, now + 50),
            )
        assertEquals("live:visible", visibleTeammates(rows, now).single().id)
        assertTrue(visibleTeammates(rows, now + 50).isEmpty())
    }

    @Test
    fun reversingDisconnectedSegmentsDoesNotInsertBridge() {
        val points =
            listOf(0 to 0.0, 0 to .001, 1 to 1.0, 1 to 1.001).map { (part, lon) ->
                TrackPoint(part, Fix(0.0, lon, 0), "test")
            }
        assertEquals(222.39, routeDistance(points), .01)
        assertEquals(routeDistance(points), routeDistance(points.reversed()), .001)
    }

    @Test
    fun photosDoNotObscureTheActorOrTopAndBottomButtons() {
        val rect = photoPlacement(390.0, 844.0, 195.0, 440.0, listOf(196.0 to 545.0))
        assertTrue(
            rect.x >= 18 &&
                rect.y >= 88 &&
                rect.x + rect.width <= 372 &&
                rect.y + rect.height <= 714
        )
        assertTrue(
            rect.x + rect.width < 153 || rect.x > 237 || rect.y + rect.height < 328 || rect.y > 453
        )
        assertEquals(1.0, jumpHeight(.53), .0001)
        assertEquals(0.0, jumpHeight(.91), .0001)
        assertEquals(1.65, actorScale(.92, 0.0), .0001)
    }

    @Test
    fun recapShutterAndArrivalMatchTimeline() {
        val points = listOf(0.0, .001).map { TrackPoint(0, Fix(0.0, it, 0), "test") }
        val mark =
            Mark(title = "midpoint", segment = 0, offsetMm = 55000, photos = listOf("trail.jpg"))
        val recap = Recap(Hike(owner = "test", marks = listOf(mark), points = points))
        val start = recap.cues.single().time
        assertNull(recap.frame(start + .91).photo)
        assertEquals("trail.jpg", recap.frame(start + .93).photo)
        assertNull(recap.frame(start + 2.40).photo)
        assertEquals(recap.frame(start).progress, recap.frame(start + 2.6).progress, 1e-6)
        assertEquals(1.0, recap.frame(recap.arrival).progress, 1e-6)
        assertEquals(1.0, recap.frame(recap.duration).celebration, 1e-6)
    }

    @Test
    fun earlyPhotoWaitsForShutterWithoutChangingStoredDistance() {
        val points = listOf(0.0, .001).map { TrackPoint(0, Fix(0.0, it, 0), "test") }
        val photo =
            Mark(title = "first", segment = 0, offsetMm = 5000, photos = listOf("early.jpg"))
        val note = Mark(title = "second", segment = 0, offsetMm = 23000)
        val recap = Recap(Hike(owner = "test", marks = listOf(photo, note), points = points))
        assertEquals(note, recap.stops.first().second)
        assertEquals(.5, recap.stops.last().first, .0001)
        assertEquals(photo, recap.stops.last().second)
        assertEquals(recap.path.cue(.5), recap.cues.single().time, .0001)
    }

    @Test
    fun stickerTransformSurvivesJournalReadAndGestureChanges() {
        val sticker =
            PhotoEdit(
                EditKind.Sticker,
                listOf(UnitPoint(.5f, .5f)),
                text = "analog",
                minutes = 12 * 60 + 43,
            )
        val moved = sticker.moved(.12f, -.7f, 12f, 450f).nextStyle()
        assertEquals(UnitPoint(.62f, 0f), moved.points.single())
        assertEquals(4f, moved.scale)
        assertEquals(90f, moved.degrees)
        assertEquals(1, moved.style)
        assertEquals(moved, PhotoEdit.read(JSONObject(moved.encoded().toString())))
        assertEquals(moved, moved.moved(Float.NaN, 0f, 1f, 2f))
        assertEquals(0, moved.nextStyle().nextStyle().nextStyle().style)
        assertEquals(0, moved.copy(text = "digital", style = 4).nextStyle().style)
    }

    @Test
    fun routeIdentityAndMarkerNamesSurviveDraftRecovery() {
        val ref =
            SegmentedTrack(
                listOf(listOf(0.0 to 0.0, 0.0 to .006)),
                "version-42",
                "山路",
                listOf(MapPin("source", 0.0 to .003, "观景台")),
            )
        val info = ref.referenceInfo().reverse()
        val copy = ReferenceInfo.decode(info.encoded())
        assertEquals(info, copy)
        assertEquals("山路", copy.title)
        assertEquals("观景台", copy.waypoints.single().label)
        assertEquals("guide:0", copy.waypoints.single().id)
        assertTrue(copy.reversed)
        assertEquals(ReferenceInfo(), ReferenceInfo.decode(ReferenceInfo().encoded()))
    }

    @Test
    fun nextMarkerFollowsWalkingDirectionAndStopsAtGaps() {
        val points =
            SegmentedTrack(
                    listOf(listOf(0.0 to 0.0, 0.0 to .006), listOf(1.0 to 1.0, 1.0 to 1.001))
                )
                .asReference()
        val pins =
            listOf(
                MapPin("1", 0.0 to .002, "A"),
                MapPin("2", 0.0 to .005, "B"),
                MapPin("3", 1.0 to 1.001, "C"),
            )
        val straight = RouteGuide(points, pins)
        val reverse = RouteGuide(points.reversed(), pins)
        val here = Fix(0.0, .003, 1000, 4.0)
        val current = straight.progress(here)!!
        assertTrue(current.segmented)
        assertEquals("B", current.marker!!.label)
        assertEquals(222.39, current.toMarker!!, .02)
        assertEquals("A", reverse.progress(here)!!.marker!!.label)
        assertNull(straight.progress(here.copy(lon = .0059))!!.marker)
        assertNull(straight.progress(here.copy(accuracy = 31.0)))
        assertNull(straight.progress(here.copy(lat = .09)))
    }

    @Test
    fun uncertainIntersectionDoesNotPointToWrongTrail() {
        val track =
            SegmentedTrack(
                listOf(listOf(0.0 to -.002, 0.0 to .002), listOf(-.003 to 0.0, .003 to 0.0))
            )
        val guide = RouteGuide(track.asReference(), emptyList())
        assertNull(guide.progress(Fix(0.0, 0.0, 1000, 6.0)))
        assertNotNull(guide.progress(Fix(.001, 0.0, 1000, 6.0)))
    }

    @Test
    fun interiorRequiresBoundaryMarginAndExcludesHoles() {
        val outer = listOf(0.0 to 0.0, 0.0 to .01, .01 to .01, .01 to 0.0, 0.0 to 0.0)
        val inner = outer.map { it.first * .2 + .004 to it.second * .2 + .004 }
        val rings = listOf(outer, inner)
        val fix = Fix(.002, .002, 1000, 8.0)
        assertNotNull(verifiedInterior(fix, rings))
        assertNull(verifiedInterior(fix.copy(lat = .00013), rings))
        assertNull(verifiedInterior(fix.copy(lat = .005, lon = .005), rings))
        assertNull(verifiedInterior(fix.copy(accuracy = 60.0), rings))
        assertNull(verifiedInterior(fix.copy(lon = .015), rings))
    }
}
