package cn.zhaodk.hiking.social

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class DeliveryContractTest {
    private val id = "584a158f-c1c4-46ac-b22c-2e3c89084fc4"

    private fun array(vararg items: Any) = JSONArray(items.toList())

    private fun data(time: Int, vararg ids: String) =
        obj(
            "server_time" to "2026-05-11T12:00:0${time}Z",
            "items" to JSONArray(ids.map { obj("session_id" to it) }),
        )

    @Test
    fun deepLinksRejectForeignPathsAndMalformedTokens() {
        listOf(
                "../",
                "author:../accounts",
                "plaza:?token=test",
                "new:$id:$id:2026-02-31",
                "invite:bad",
                "invite:$id." + "a".repeat(65),
            )
            .forEach { assertEquals("invalid", startPage(false, null, it).kind) }
        assertEquals("invalid", startPage(true, "$id?x=true", null).kind)
        assertEquals("author", startPage(false, null, "author:$id").kind)
        assertEquals("place-map", startPage(false, null, "place-map:$id").kind)
        assertEquals("create", startPage(false, null, "new:$id::2026-02-27").kind)
        assertEquals("join", startPage(false, null, "invite:$id." + "f".repeat(64)).kind)
        assertEquals("create", startPage(false, null, "new:").kind)
    }

    @Test
    fun positionFramesWaitForCompletionAndRejectDelayedSnapshots() {
        val state = PositionAccumulator(id, true)
        fun event(page: JSONObject) =
            obj("type" to "team.positions", "room_id" to id, "positions" to page)
        assertNull(state.frame(event(data(0, "wrong"))))
        assertNull(state.frame(event(data(1, "a")).put("reset", true).put("more", true)))
        assertNull(state.snapshot(data(0, "stale")))
        assertEquals(
            listOf("a", "b"),
            state.frame(event(data(1, "b")))?.map { it.str("session_id") },
        )
        assertNull(state.frame(event(data(2)).put("removed", array("a")).put("more", true)))
        assertEquals(
            listOf("b", "c"),
            state.frame(event(data(2, "c")))?.map { it.str("session_id") },
        )
        assertNull(state.snapshot(data(1, "a")))
        assertTrue(state.frame(obj("type" to "access.revoked", "room_id" to id))!!.isEmpty())
        assertNull(state.snapshot(data(3, "a")))
        assertNull(state.frame(event(data(4, "b"))))
    }

    @Test
    fun avatarStreamDoesNotAcceptTeamEventsOrForeignRooms() {
        val state = PositionAccumulator(id, false)
        val frame = obj("type" to "avatar.positions", "reset" to true, "avatars" to data(1, "a"))
        assertNull(state.frame(frame.put("room_id", "other")))
        assertNull(state.frame(frame.put("room_id", id).put("type", "team.positions")))
        assertEquals(
            "a",
            state.frame(frame.put("type", "avatar.positions"))!!.single().str("session_id"),
        )
    }

    @Test
    fun anonymousPresenceSendsOnlyCoarseCellAndRejectsHoles() {
        val anonymous = placeSample(false, 30.0123, 110.0123)
        assertEquals("g:11001:3001", anonymous.getString("area_key"))
        assertFalse(anonymous.has("point"))
        assertEquals("g:-1:-1", placeSample(false, -.001, -.001).getString("area_key"))
        val outer =
            listOf(29.0 to 109.0, 31.0 to 109.0, 31.0 to 111.0, 29.0 to 111.0, 29.0 to 109.0)
        val hole = outer.map { 30.0 + (it.first - 30.0) * .1 to 110.0 + (it.second - 110.0) * .1 }
        assertTrue(insideVerifiedArea(30.5, 110.5, listOf(outer, hole)))
        assertFalse(insideVerifiedArea(30.0, 110.0, listOf(outer, hole)))
        assertFalse(insideVerifiedArea(30.5, 110.5, listOf(outer.dropLast(1))))
        assertFalse(insideVerifiedArea(Double.NaN, 110.5, listOf(outer)))
    }

    @Test
    fun centralizedCounterAvoidsDuplicateTripNotices() {
        val server =
            obj(
                "counters" to obj("service_unread" to 3),
                "items" to array(obj("scene" to "plan.changed"), obj("scene" to "outing.invite")),
            )
        assertNull(noticeService(server, 3))
        val row =
            obj(
                "scene" to "social.follow",
                "summary" to "followed",
                "sort_at" to "2026-05-11T00:00:00Z",
            )
        server.getJSONArray("items").put(row)
        assertEquals(2, noticeService(server, 1)!!.getInt("unread"))
        assertEquals("followed", noticeService(server, 5)!!.getString("preview"))
        assertEquals(0, noticeService(server, 5)!!.getInt("unread"))
    }

    @Test
    fun unfollowCannotKeepStaleMutualChatPrivileges() {
        val before =
            obj(
                "following" to true,
                "contact_id" to "key",
                "is_mutual" to true,
                "relation_revision" to 4,
            )
        assertSame(
            before,
            relationship(before, obj("following" to false, "relation_revision" to 2)),
        )
        val after = relationship(before, obj("following" to false, "relation_revision" to 5))
        assertFalse(after.getBoolean("is_mutual"))
        assertFalse(after.has("contact_id"))
        assertTrue(before.has("contact_id"))
    }
}

class ChatActionContractTest {
    private val id = "584a158f-c1c4-46ac-b22c-2e3c89084fc4"

    @Test
    fun stableContactIdentifierTakesPrecedenceOverToken() {
        val card = obj("contact_id" to id, "contact_token" to "short-lived")
        val existing = contactPayload(card)
        assertEquals(id, existing.getString("contact_id"))
        assertFalse(existing.has("contact_token"))
        card.remove("contact_id")
        val newContact = contactPayload(card)
        assertEquals("short-lived", newContact.getString("contact_token"))
        assertFalse(newContact.has("contact_id"))
        assertThrows(IllegalArgumentException::class.java) { contactPayload(JSONObject()) }
    }

    @Test
    fun manualPinBindsToItineraryAndPreservesLatitudeLongitudeOrder() {
        val instant = java.time.Instant.parse("2026-05-11T00:00:01Z")
        val payload = teamPinPayload(id, id, 30.0 to 110.0, " ", instant)
        assertEquals("team_pin", payload.getString("kind"))
        val pin = payload.getJSONObject("pin")
        assertEquals(id, pin.getString("route_version_id"))
        assertEquals("集合点", pin.getString("label"))
        assertEquals("manual", pin.getString("source"))
        assertEquals(30.0, pin.getJSONObject("point").getDouble("lat"), 0.0)
        assertEquals(110.0, pin.getJSONObject("point").getDouble("lon"), 0.0)
        assertThrows(IllegalArgumentException::class.java) {
            teamPinPayload(id, id, 110.0 to 30.0, "", instant)
        }
    }
}
