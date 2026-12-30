package cn.zhaodk.hiking.core

import cn.zhaodk.hiking.recording.*
import org.junit.Assert.*
import org.junit.Test

class ProtocolTest {
    @Test
    fun envelopes() {
        assertEquals(2, decodeResponse(200, """{"code":0,"data":{"id":2}}""").getInt("id"))
        assertTrue(decodeResponse(204, "").length() == 0)
        assertEquals(2, decodeResponse(200, """{"data":[{},{}]}""").getJSONArray("items").length())
        assertThrows(ApiError::class.java) {
            decodeResponse(409, """{"code":-1,"msg":"REVISION_CONFLICT"}""")
        }
        assertThrows(java.io.IOException::class.java) {
            decodeResponse(200, "<html>wrong service</html>")
        }
    }

    @Test
    fun snapshotIsStableAndKeepsUnlocatedPhotosOutOfWaypoints() {
        val start = 1725000000000L
        val hike =
            Hike(
                owner = "100",
                start = start,
                end = start + 10000,
                activeMs = 5000,
                points =
                    listOf(
                        TrackPoint(0, Fix(27.0, 114.0, start), "start"),
                        TrackPoint(0, Fix(27.1, 114.2, start + 5000), "start"),
                    ),
                marks =
                    listOf(
                        Mark(title = "photo", photos = listOf("a")),
                        Mark(title = "point", lat = 27.0, lon = 114.0, photos = listOf("b")),
                    ),
            )
        val photos = mapOf("a" to "file1", "b" to "file2")
        val body = snapshot(hike, "track", photos)
        assertEquals(body.toString(), snapshot(hike, "track", photos).toString())
        assertEquals(1, body.getJSONArray("waypoints").length())
        assertEquals(
            "activity_photo",
            body.getJSONArray("attachments").getJSONObject(0).getString("role"),
        )
        assertEquals(
            "waypoint_photo",
            body.getJSONArray("attachments").getJSONObject(1).getString("role"),
        )
        val revision = body.getJSONObject("revision")
        assertEquals(5.0, revision.getDouble("active_s"), .001)
        assertEquals(
            114.0,
            revision.getJSONArray("track_endpoints").getJSONArray(0).getDouble(0),
            0.0,
        )
    }

    @Test
    fun publicGeometryDoesNotBridgePausesOrIncludeTrimmedEnds() {
        val points =
            List(100) { i -> TrackPoint(i / 50, Fix(30.0, 110.0 + i * .001, i * 1000L), "start") }
        val track = PublicTrack(Hike(owner = "user", points = points), 200)
        val lines = track.geometry(12)
        assertEquals(2, lines.length())
        assertTrue(lines.getJSONArray(0).getJSONArray(0).getDouble(0) > 110.002)
        assertTrue(lines.getJSONArray(0).length() + lines.getJSONArray(1).length() <= 12)
        assertThrows(IllegalArgumentException::class.java) {
            PublicTrack(Hike(owner = "user", points = points), 6000).geometry(12)
        }
    }

    @Test
    fun capturesPreserveTheirOwnTimesAndSegments() {
        val start = 1725000000000L
        val mark =
            Mark(
                title = "along",
                photos = listOf("a", "b"),
                lat = 27.0,
                lon = 114.0,
                captures = listOf(ShotCapture(start, 0, 12000), ShotCapture(start + 9000, 1, 0)),
            )
        val hike =
            Hike(
                owner = "me",
                marks = listOf(mark),
                start = start,
                end = start + 12000,
                activeMs = 9000,
            )
        val photos = mapOf("a" to "one", "b" to "two")
        val a = snapshot(hike, "track", photos).getJSONArray("attachments")
        val first = a.getJSONObject(0)
        val second = a.getJSONObject(1)
        assertEquals("segment-0", first.getString("segment_id"))
        assertEquals("segment-1", second.getString("segment_id"))
        assertEquals(0L, second.getLong("offset_mm"))
        assertNotEquals(first.getString("captured_at"), second.getString("captured_at"))
        assertFalse(
            snapshot(hike, null, photos)
                .getJSONArray("attachments")
                .getJSONObject(1)
                .has("segment_id")
        )
    }
}
