package cn.zhaodk.hiking.social

import java.time.Instant
import java.time.ZonedDateTime
import org.junit.Assert.*
import org.junit.Test

class SocialContractTest {
    private val today = Instant.parse("2026-08-21T08:00:00Z")

    @Test
    fun mountedAppUsesSameHostAndDisallowsExternalTicketPaths() {
        val route = "/ws/v1/hiking/map-chat/"
        assertEquals(
            "wss://server/hiking$route",
            socketAddress("https://server/hiking/api/v1/", route),
        )
        assertEquals(
            "wss://server/hiking$route",
            socketAddress("https://server/hiking/api/v1/", "/hiking$route"),
        )
        assertEquals(
            "ws://localhost:18286$route",
            socketAddress("http://localhost:18286/api/v1/", route),
        )
        assertThrows(IllegalArgumentException::class.java) {
            socketAddress("https://server/api/v1/", "https://outside.example$route")
        }
        assertThrows(IllegalArgumentException::class.java) {
            socketAddress("https://server/api/v1/", "$route?ticket=foo")
        }
    }

    @Test
    fun destinationChatDefaultsToNoLocation() {
        val cmd = messagePayload("key", " 内容 ", true, null, emptyList())
        assertEquals("key", cmd.getString("client_message_id"))
        assertEquals("内容", cmd.getString("body"))
        assertEquals("unknown", cmd.getJSONObject("presence_snapshot").getString("identity"))
        assertEquals("omitted", cmd.getJSONObject("location").getString("state"))
        assertFalse(cmd.has("reply_to_id"))
    }

    @Test
    fun uploadOrderGenerationAndReplyArePreserved() {
        val photos =
            listOf(
                obj("media_id" to "second", "generation" to 2),
                obj("media_id" to "first", "generation" to 9),
            )
        val cmd = messagePayload("key", "", false, "message", photos)
        assertEquals("album", cmd.getString("kind"))
        assertEquals("grid", cmd.getString("presentation"))
        assertEquals("second", cmd.getJSONArray("media_ids").getString(0))
        assertEquals(9, cmd.getJSONArray("upload_generations").getInt(1))
        assertEquals("message", cmd.getString("reply_to_id"))
        assertFalse(cmd.has("presence_snapshot"))
        assertFalse(cmd.has("location"))
        assertFalse(cmd.has("body"))
        assertEquals(
            "image",
            messagePayload("key", "", false, null, photos.take(1)).getString("kind"),
        )
        assertEquals(
            "image_text",
            messagePayload("key", "photo", false, null, photos.take(1)).getString("kind"),
        )
    }

    @Test
    fun weekendWindowUsesShanghaiCalendarAndNeverStartsInPast() {
        val (from, until) = discoverTimes(true, today)
        assertEquals(Instant.parse("2026-08-21T16:00:00Z"), from)
        assertEquals(Instant.parse("2026-08-23T16:00:00Z"), until)
        val saturday = today.plusSeconds(86400)
        assertEquals(saturday, discoverTimes(true, saturday).first)
        assertNull(discoverTimes(false, today).second)
    }

    @Test
    fun teamTabRequiresEligibleOwnerPlan() {
        val data =
            obj(
                "visibility" to "public",
                "role" to "organizer",
                "lifecycle" to "scheduled",
                "meet_at" to today.plusSeconds(30).toString(),
            )
        assertTrue(activeCreated(data, today))
        assertFalse(activeCreated(data, today.plusSeconds(30)))
        data.put("visibility", "private")
        assertFalse(activeCreated(data, today))
        data
            .put("visibility", "invite")
            .put("lifecycle", "confirmed")
            .put("ends_eta", today.plusSeconds(60).toString())
        assertTrue(activeCreated(data, today))
        assertFalse(activeCreated(data, today.plusSeconds(61)))
        data.put("role", "member")
        assertFalse(activeCreated(data, today))
    }

    @Test
    fun urgentItineraryChangesPrecedeConfirmedThenPending() {
        fun plan(status: String) =
            obj(
                "application_status" to status,
                "lifecycle" to "scheduled",
                "visibility" to "invite",
            )
        val result =
            upcoming(
                listOf(
                    plan("pending"),
                    plan("accepted"),
                    plan("reconfirm"),
                    plan("rejected"),
                    plan("accepted").put("ends_eta", today.toString()),
                    plan("accepted").put("visibility", "private"),
                ),
                today,
            )
        assertEquals(
            listOf("reconfirm", "accepted", "pending"),
            result.map { it.str("application_status") },
        )
    }

    @Test
    fun timestampsFollowLocalDayAndYear() {
        val now = ZonedDateTime.parse("2026-08-21T23:00:00+08:00")
        assertEquals("08:00", stamp("2026-08-21T00:00:00Z", now))
        assertEquals("2025/7/1", stamp("2025-07-01T11:30:00+08:00", now))
        assertEquals("", stamp("broken", now))
    }
}
