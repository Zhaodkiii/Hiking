package cn.zhaodk.hiking.social

import cn.zhaodk.hiking.core.ApiError
import java.io.IOException
import java.time.LocalDate
import java.time.ZoneOffset
import java.time.ZonedDateTime
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class DeliveryPolicyTest {
    private fun room() =
        obj(
            "room_id" to "room",
            "visibility_revision" to 7,
            "capabilities" to JSONArray(listOf("send", "image", "text")),
            "team" to obj("membership_epoch" to 3L, "itinerary_revision" to 4L),
            "limits" to obj("photos_per_send" to 9),
        )

    @Test
    fun staleVisibilityOrMembershipCannotReplay() {
        val before = deliveryScope(room())
        assertTrue(canDeliver(before, room(), 9))
        assertFalse(canDeliver(before, room(), 10))
        assertFalse(canDeliver(before, room().put("visibility_revision", 9), 0))
        assertFalse(canDeliver(before, room().put("room_id", "other"), 0))
        for (key in listOf("membership_epoch", "itinerary_revision")) {
            val fresh = room()
            fresh.getJSONObject("team").put(key, 10L)
            assertFalse(canDeliver(before, fresh, 1))
        }
    }

    @Test
    fun mediaAndTextAuthorizationAreEvaluatedSeparately() {
        val before = deliveryScope(room())
        val textOnly = room().put("capabilities", JSONArray(listOf("send", "text")))
        assertTrue(canDeliver(before, textOnly, 0))
        assertFalse(canDeliver(before, textOnly, 1))
        assertFalse(canDeliver(before, room().put("capabilities", JSONArray(listOf("read"))), 0))
    }

    @Test
    fun outboxRecoveryCannotCrossServerAccountOrRoom() {
        val first = outboxKey("server", "user", "room")
        assertEquals(first, outboxKey("server", "user", "room"))
        assertNotEquals(first, outboxKey("server", "other", "room"))
        assertNotEquals(first, outboxKey("server", "user", "other"))
        assertNotEquals(first, outboxKey("other", "user", "room"))
    }

    @Test
    fun networkAndTransientFailuresRetryButPermanentRejectionsStop() {
        fun response(status: Int) = ApiError(status, "rejected", "reason", JSONObject())
        listOf(401, 403, 404, 409, 410, 422).forEach { assertFalse(retryDelivery(response(it))) }
        listOf(408, 429, 500, 503).forEach { assertTrue(retryDelivery(response(it))) }
        assertTrue(retryDelivery(IOException()))
        assertFalse(retryDelivery(IllegalStateException()))
    }

    private fun message(sec: Long) =
        obj(
            "id" to sec.toString(),
            "kind" to "text",
            "published_at" to
                java.time.Instant.parse("2026-12-22T10:00:00Z").plusSeconds(sec).toString(),
            "author" to obj("id" to "friend"),
        )

    @Test
    fun repeatedSenderGroupsForTwoMinutesExceptUnreadOrIdentityChange() {
        assertTrue(groupMessage(message(0), message(120), "", ZoneOffset.UTC))
        assertFalse(groupMessage(message(0), message(121), "", ZoneOffset.UTC))
        assertFalse(groupMessage(message(0), message(50), "50", ZoneOffset.UTC))
        assertFalse(
            groupMessage(message(0), message(20).put("identity", "onsite"), "", ZoneOffset.UTC)
        )
        assertFalse(
            groupMessage(
                message(0),
                message(20).put("author", obj("id" to "another")),
                "",
                ZoneOffset.UTC,
            )
        )
    }

    @Test
    fun timelineBreaksAtFiveMinutesOrLocalMidnight() {
        val now = ZonedDateTime.parse("2026-12-22T14:00:00Z")
        assertNull(sectionTime(message(0), message(299), now))
        assertNotNull(sectionTime(message(0), message(300), now))
        assertNotNull(
            sectionTime(message(-1), message(0), now.withZoneSameInstant(ZoneOffset.ofHours(14)))
        )
    }

    @Test
    fun visitorWindowPreservesPrivateSoloAndVersionFilters() {
        val day = LocalDate.parse("2026-12-22")
        fun person(id: String, hour: String) =
            obj("id" to id, "day" to day.toString(), "route_id" to "A", "departure" to hour)
        val calendar =
            obj(
                "teams" to JSONArray().put(person("team", "08:10").put("capacity", 4)),
                "people" to
                    JSONArray()
                        .put(person("hidden", "07:40"))
                        .put(person("mine", "07:50").put("mine", true))
                        .put(person("another", "08:30").put("visible", true).put("route_id", "B")),
            )
        assertEquals(listOf("mine", "team"), plazaVisitors(calendar, "A", day).map { it.str("id") })
        assertEquals(3, plazaVisitors(calendar, null, null).size)
        assertTrue(plazaVisitors(calendar, null, day.plusDays(1)).isEmpty())
    }
}

class TrailInviteCompatibilityTest {
    @Test
    fun numericInvitesKeepLeadingZeroAndRejectAmbiguousOrForeignLinks() {
        listOf(
                "012345",
                "hiking-team:012345",
                "hiking://team/012345",
                "邀请你加入徒步队伍\nhiking://team/012345\n微信扫码可加入",
            )
            .forEach { assertEquals("012345", teamInviteCode(it)) }
        listOf(
                "12345",
                "0123450",
                "１２３４５６",
                "hiking://team/123456?next=2",
                "https://team/123456",
                "hiking://team/123456 hiking://team/654321",
            )
            .forEach { assertNull(teamInviteCode(it)) }
    }

    @Test
    fun generatedQrReadsBackAsInvitationWithoutNetwork() {
        val m = teamInviteMatrix("012345")
        val pixels =
            IntArray(m.width * m.height) { i ->
                if (m[i % m.width, i / m.width]) 0xff000000.toInt() else -1
            }
        assertEquals(
            "012345",
            decodeTeamQR(com.google.zxing.RGBLuminanceSource(m.width, m.height, pixels)),
        )
    }

    @Test
    fun routeDateAndTeamIdentifiersStayInTheirOwnFields() {
        val destination = uuid()
        val route = uuid()
        val team = uuid()
        fun link(path: String) = startPage(false, null, path)
        val args = "$route:2026-12-29:$team"
        assertEquals(Page("plaza", destination, args), link("plaza:$destination:$args"))
        assertEquals("invalid", link("plaza:$destination:$route:2026-13-29:$team").kind)
        assertEquals("invalid", link("plaza:$destination:$args:extra").kind)
        assertEquals("invalid", link("plaza:$destination:$route:2026-12-29:../../../").kind)
        assertEquals(Page("join", "000987"), link("teamcode:000987"))
        assertEquals("invalid", link("teamcode:1234567").kind)
    }

    @Test
    fun rosterDoesNotInventPrivatePortraitsOrHidePositions() {
        val own = cn.zhaodk.hiking.presets[1]
        val other = cn.zhaodk.hiking.presets[2]
        val team =
            obj(
                "capacity" to 4,
                "size" to 3,
                "member_looks" to
                    JSONArray().put(JSONObject.NULL).put(other.json()).put(JSONObject.NULL),
            )
        assertEquals(listOf(null, other, null), team.lineup(own))
        assertEquals(listOf(own, other, null), team.put("member", true).lineup(own))
        assertEquals(listOf(null), obj("name" to "private").lineup(own))
    }
}

class TeamScheduleTest {
    @Test
    fun quickCreateMatchesHikingPlanDraftForTomorrowAndToday() {
        val now = java.time.LocalDateTime.parse("2026-12-30T13:30:00")
        val day = now.toLocalDate()
        val tomorrow = teamSchedule(day.plusDays(1), now)
        assertEquals(day.plusDays(1).atTime(8, 0), tomorrow["starts_at"])
        assertEquals(day.plusDays(1).atTime(7, 30), tomorrow["meet_at"])
        assertEquals(day.plusDays(1).atTime(14, 0), tomorrow["ends_eta"])
        assertEquals(tomorrow["meet_at"], tomorrow["signup_ends_at"])
        val same = teamSchedule(day, now)
        assertEquals(day.atTime(14, 30), same["starts_at"])
        assertEquals(day.atTime(14, 0), same["meet_at"])
    }

    @Test
    fun lateNightTripNeverStartsOnAnotherDay() {
        val now = java.time.LocalDateTime.parse("2026-12-30T23:40:00")
        val draft = teamSchedule(now.toLocalDate(), now)
        assertEquals(now.toLocalDate().atTime(23, 59, 59), draft["starts_at"])
        assertTrue(draft.getValue("signup_ends_at") > now)
        assertTrue(draft.getValue("ends_eta") > draft.getValue("starts_at"))
    }
}

class AttachmentResourceTest {
    @Test
    fun onlyStableResourceIdentifiersAreSent() {
        val id = uuid()
        val resource =
            resourceCommand("地点", obj("id" to id, "name" to "山", "cover_url" to "private"), uuid())
                .getJSONObject("resource")
        assertEquals(id, resource.getString("destination_id"))
        assertFalse(resource.has("cover_url"))
        assertFalse(resource.has("name"))
    }

    @Test
    fun privatePlansDemoRoutesAndUnavailableFavoritesAreRejected() {
        val row =
            obj(
                "id" to uuid(),
                "lifecycle" to "scheduled",
                "visibility" to "private",
                "version_id" to uuid(),
                "coverage" to "complete",
                "demo" to true,
                "available" to false,
            )
        listOf("路线", "行程", "收藏").forEach {
            assertTrue(runCatching { resourceCommand(it, row, uuid()) }.isFailure)
        }
    }
}
