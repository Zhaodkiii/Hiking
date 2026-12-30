package cn.zhaodk.hiking.recording

import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class AlbumPublicationTest {
    private val grouped =
        Mark(
            title = "活动相册",
            photos = listOf("a", "b"),
            captures = listOf(ShotCapture(100), ShotCapture(200)),
        )
    private val photo = Mark(title = "照片", photos = listOf("c"))
    private val stop = Mark(title = "活动相册", lat = 0.0, lon = 0.0, photos = listOf("d"))
    private val hike =
        Hike(owner = "test", marks = listOf(grouped, stop, photo), start = 0, end = 500)

    @Test
    fun coverSwitchKeepsCaptureTimesAndTrailMarkers() {
        val swapped = hike.changeAlbum("b", false)
        assertEquals(listOf("b", "a", "c"), swapped.albumPaths)
        assertEquals(200L, swapped.marks.first().capture(0).time)
        val selected = swapped.changeAlbum("c", false)
        assertEquals(listOf("c", "b", "a"), selected.albumPaths)
        assertEquals(stop, selected.marks[1])
        assertEquals(selected, selected.changeAlbum("d", true))
        val deleted = selected.changeAlbum("c", true).changeAlbum("b", true)
        assertEquals(listOf("a"), deleted.albumPaths)
        assertEquals(100L, deleted.marks.single { it.albumEntry }.capture(0).time)
        assertEquals(listOf(stop), deleted.changeAlbum("a", true).marks)
    }

    @Test
    fun reviewReferencesServerAttachmentIdsNeverPaths() {
        val reviewed =
            hike
                .changeAlbum("c", false)
                .copy(
                    review =
                        JSONObject().put("rating", 5).put("cover_attachment_id", "stale").toString()
                )
        val body = snapshot(reviewed, null, listOf("a", "b", "c", "d").associateWith { "file-$it" })
        val attachments = body.getJSONArray("attachments")
        val cover = attachments.getJSONObject(0)
        assertEquals("file-c", cover.getString("file_id"))
        assertEquals("review_photo", cover.getString("role"))
        assertEquals("waypoint_photo", attachments.getJSONObject(1).getString("role"))
        val review = body.getJSONObject("revision").getJSONObject("review")
        assertEquals(cover.getString("attachment_id"), review.getString("cover_attachment_id"))
        val ids = review.getJSONArray("photo_attachment_ids")
        assertEquals(3, ids.length())
        for ((i, position) in listOf(0, 2, 3).withIndex()) assertEquals(
            attachments.getJSONObject(position).getString("attachment_id"),
            ids.getString(i),
        )
    }

    @Test
    fun unratedAlbumAttachmentsStayIndependentOfReview() {
        val body = snapshot(hike, null, listOf("a", "b", "c", "d").associateWith { "file-$it" })
        assertFalse(body.getJSONObject("revision").has("review"))
        assertEquals(
            "activity_photo",
            body.getJSONArray("attachments").getJSONObject(0).getString("role"),
        )
        val single =
            hike.copy(marks = listOf(stop), review = """{"rating":5,"cover_attachment_id":"old"}""")
        val result =
            snapshot(single, null, mapOf("d" to "file-d"))
                .getJSONObject("revision")
                .getJSONObject("review")
        assertFalse(result.has("cover_attachment_id"))
        assertEquals(0, result.getJSONArray("photo_attachment_ids").length())
    }

    private fun line(vararg lon: Double, segment: Int = 0) =
        lon.map { TrackPoint(segment, Fix(0.0, it, 0), "test") }

    @Test
    fun asymmetricCroppingInterpolatesInsideASingleEdge() {
        val trip = hike.copy(points = line(0.0, .01))
        val track = PublicTrack(trip, 100, 250)
        val visible = track.lines.single()
        assertEquals(2, visible.size)
        assertEquals(100.0, trip.points.first().fix.meters(visible.first()), .00001)
        assertEquals(250.0, trip.points.last().fix.meters(visible.last()), .00001)
        assertEquals(762, track.meters)
        assertEquals(visible.first().lon, track.bbox().getDouble(0), .000001)
        assertThrows(IllegalArgumentException::class.java) {
            PublicTrack(trip, 1112, 0).geometry(12)
        }
        assertThrows(IllegalArgumentException::class.java) { PublicTrack(trip, -1, 200) }
    }

    @Test
    fun antimeridianAndPauseContributeNoTravelDistance() {
        val path =
            PublicationPath(
                hike.copy(
                    points =
                        line(179.999, 179.999, 180.0, -180.0, -179.999) +
                            line(.01, .011, segment = 1)
                )
            )
        assertEquals(333.585, path.length, .001)
        assertEquals(3, path.cropped(0, 0).size)
        val kept = path.cropped(112, 112).single()
        assertTrue(kept.first().lon < -179.99)
        assertEquals(path.length - 224, kept.first().meters(kept.last()), .001)
    }
}
