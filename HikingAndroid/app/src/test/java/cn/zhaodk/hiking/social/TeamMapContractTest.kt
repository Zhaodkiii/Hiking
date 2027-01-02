package cn.zhaodk.hiking.social

import cn.zhaodk.hiking.explore.Route
import cn.zhaodk.hiking.recording.Fix
import cn.zhaodk.hiking.recording.Hike
import java.time.Instant
import org.json.JSONArray
import org.junit.Assert.*
import org.junit.Test

class TeamMapContractTest {
    private val id = "b6274f89-a50e-4c3a-92d1-505c67082d31"
    private val other = "e16d85ba-4868-4ba4-b94f-08570f5963c8"

    @Test
    fun teamEntryUsesRoomIdAndRoundTripDoesNotDuplicatePages() {
        val start = startPage(false, "teammap:$id", null)
        assertEquals(Page("positions", id), start)
        assertEquals(Page("room", id), startPage(false, id, null))
        assertEquals(Page("person", other, id), startPage(false, "mapprofile:$id:$other", null))
        assertEquals(Page("invalid"), startPage(false, "teammap:../", null))
        assertEquals(Page("invalid"), startPage(false, "mapprofile:$id:x", null))
        val nav = Navigation(start, {}, { _, _ -> }, {}, {}, { _, _ -> })
        repeat(4) {
            nav.go(Page("room", id))
            nav.go(start)
            assertEquals(listOf(start), nav.stack.toList())
        }
        nav.go(Page("room", other))
        assertEquals(2, nav.stack.size)
    }

    @Test
    fun browsingUsesOnlyTheRoundedCenterAndMapMembershipIsByPlan() {
        assertEquals(CHAT + "plan-live/nearby/?lat=31.23&lon=117.46", nearbyPath(31.23456 to 117.45678))
        assertEquals(Page("teampanel", "-31.25,-117.40"), startPage(false, "teampanel:-31.25,-117.40", null))
        assertEquals(Page("invalid"), startPage(false, "teampanel:90.01,0", null))
        assertNull(teamCenter("NaN,0"))
        assertNull(teamCenter("31,189"))
        assertThrows(IllegalArgumentException::class.java) { nearbyPath(93.0 to 115.0) }
        for (action in listOf("status", "apply", "withdraw")) {
            val command = nearbyCommand(id, action)
            assertTrue(command.getBoolean("via_map"))
            assertEquals(id, command.getString("plan_id"))
            assertEquals(action, command.getString("action"))
            assertFalse(command.has("code"))
        }
    }

    @Test
    fun sharingRequiresThisAccountRecordingThisExactTeamWithoutPause() {
        val active = Hike(owner = "me", planId = id)
        assertTrue(recordingOnTeam(active, "me", id))
        assertFalse(recordingOnTeam(active, "you", id))
        assertFalse(recordingOnTeam(active, "me", other))
        assertFalse(recordingOnTeam(active.copy(pauseReason = "manual"), "me", id))
        assertFalse(recordingOnTeam(active.copy(end = 1), "me", id))
        assertFalse(recordingOnTeam(null, "me", id))
    }

    @Test
    fun teamProgressNeverProjectsToAnArtificialSegmentGap() {
        val lines = listOf(
            listOf(0.0 to 0.0, 0.0 to .01),
            listOf(0.0 to .03, 0.0 to .04),
        )
        assertEquals(.75, requireNotNull(teamProgress(Fix(0.0, .035, 0), lines)), .0001)
        assertNull(teamProgress(Fix(0.0, .02, 0), lines))
        assertNull(teamProgress(Fix(.001, .005, 0), lines))
        assertNull(teamProgress(Fix(0.0, .005, 0), emptyList()))
    }

    @Test
    fun nearbyLocationExpiresByServerTimeAndIncludesOnlyFreshDistance() {
        val now = Instant.parse("2026-08-01T10:00:00Z")
        val peer = obj(
            "point" to obj("lat" to 30, "lon" to 110),
            "session_id" to "lease",
            "author" to obj("id" to id, "name" to "乙"),
            "sampled_at" to now.toString(),
            "expires_at" to now.plusSeconds(60).toString(),
            "stationary" to true, "heading_deg" to 187, "progress" to .45,
        )
        val fix = Fix(30.0, 110.0, now.toEpochMilli())
        assertEquals("已停留 · 线路 45% · 朝向 187° · 距你 0 米", teamPosition(peer, now, fix)?.area)
        assertFalse(teamPosition(peer, now.plusSeconds(31), fix)!!.area.contains("距你"))
        assertNull(teamPosition(peer, now.plusSeconds(60), fix))
    }

    @Test
    fun approvedMediaGetsPlaceholderWhileRevokedAndCrossRoomMessagesDisappear() {
        fun message(n: Int) = obj(
            "room_id" to id, "id" to "m$n", "publish_seq" to n.toString(),
            "kind" to "text", "body" to "text", "version" to 1,
        )
        val rows = listOf(
            message(3).put("kind", "image").put("body", "")
                .put("attachments", JSONArray().put(obj("visibility" to "visible"))),
            message(2).put("kind", "revoked").put("version", 2), message(2),
            message(1), message(4).put("room_id", other), message(5).put("kind", "system"),
        )
        val visible = liveMessageRows(rows, id)
        assertEquals(listOf("m1", "m3"), visible.map { it.str("id") })
        assertTrue(visible.last().str("body").isNotBlank())
        assertEquals("", rows.first().str("body"))
        assertEquals("m11", liveMessageRows((1..60).map { message(it) }, id).first().str("id"))
    }

    @Test
    fun onlyPinnedNonDemoRoutesWithCoverageAndMatchingDestinationAreEligible() {
        fun version() = obj(
            "id" to id, "version_id" to other, "version_no" to 1, "destination_id" to id,
            "coverage" to "partial", "distance_m" to 500,
        )
        checkedTeamRoute(Route(version()), other, id)
        assertThrows(IllegalStateException::class.java) { checkedTeamRoute(Route(version()), id, id) }
        assertThrows(IllegalStateException::class.java) { checkedTeamRoute(Route(version()), other, other) }
        assertThrows(IllegalStateException::class.java) {
            checkedTeamRoute(Route(version().put("demo", true)), other, id)
        }
        assertThrows(IllegalStateException::class.java) {
            checkedTeamRoute(Route(version().put("coverage", "none")), other, id)
        }
    }
}
