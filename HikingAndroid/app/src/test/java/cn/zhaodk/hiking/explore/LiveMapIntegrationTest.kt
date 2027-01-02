package cn.zhaodk.hiking.explore

import java.time.Instant
import java.util.UUID
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class LiveMapIntegrationTest {
    @Test
    fun firstPresenceSnapshotOnlySetsDefaultOnce() {
        val waiting = LiveRouteVisibility.Waiting
        assertFalse(waiting.visible)
        assertFalse(waiting.receive(true).visible)
        assertFalse(waiting.receive(true).receive(false).visible)
        assertTrue(waiting.receive(false).receive(true).visible)
        assertTrue(waiting.toggle().receive(true).visible)
        assertFalse(LiveRouteVisibility.Preview.receive(true).visible)
        assertFalse(LiveRouteVisibility.Preview.toggle().receive(false).visible)
    }

    @Test
    fun routeTapFindsNearestIndependentSegmentWithinTwelvePoints() {
        val paths = listOf(
            "a" to listOf(30.0 to 115.0, 30.0 to 115.01),
            "b" to listOf(30.0003 to 115.0, 30.0003 to 115.01),
            "a" to listOf(30.02 to 115.01, 30.02 to 115.1),
        )
        assertEquals("b", closestTrack(30.00028 to 115.002, 15.0, paths))
        assertEquals("a", closestTrack(30.00001 to 115.005, 15.0, paths))
        assertEquals("a", closestTrack(30.02 to 115.01, 15.0, paths))
        assertNull(closestTrack(30.01 to 115.01, 15.0, paths))
        assertNull(closestTrack(30.00028 to 115.002, 20.0, paths))
    }

    @Test
    fun publicQueryRequiresZoomAndOnlyPassesRoundedCenter() {
        val view = MapViewport(30.04, 30.0, 115.0, 115.6, 30.02387 to 115.4872, 12.0)
        assertEquals("teampanel:30.02,115.49", teamPanelTarget(view))
        assertEquals("teampanel", teamPanelTarget(view.copy(north = 31.0)))
        assertEquals("teampanel", teamPanelTarget(view.copy(center = Double.NaN to 115.0)))
        assertEquals("teampanel", teamPanelTarget(null))
    }

    @Test
    fun sameCellTeamsShareOneMarkerAndRemoveInvalidOrStalePositions() {
        val now = Instant.parse("2026-12-25T12:30:00Z")
        fun team(age: Long = 0, ttl: Long = 30) = JSONObject()
            .put("plan_id", UUID.randomUUID().toString())
            .put("lat", 31.0).put("lon", 115.01)
            .put("sampled_at", now.minusSeconds(age).toString())
            .put("expires_at", now.plusSeconds(ttl).toString())
        val first = team()
        val second = team(1799)
        val groups = nearbyCells(listOf(first, first, second, team(-11), team(1800), team(ttl = 0)), now)
        assertEquals(listOf(first, second), groups.values.single())
        assertTrue(nearbyCells(listOf(first, second), now.plusSeconds(30)).isEmpty())
    }

    @Test
    fun nearLoopEndpointThresholdIsTwentyFiveMeters() {
        val start = 30.0 to 115.0
        assertTrue(metersBetween(start, 30.0002 to 115.0) < 25.0)
        assertTrue(metersBetween(start, 30.0003 to 115.0) > 25.0)
    }

    @Test
    fun liveMarkersRejectMalformedLocationsDuplicatesAndUntrustedPhotoIds() {
        val marker = JSONObject().put("id", "a").put("lat", 30).put("lon", 117).put("photos", org.json.JSONArray())
        assertEquals("a", liveMarkers("[$marker]".toByteArray()).single().text("id"))
        assertTrue(runCatching { liveMarkers("[$marker,$marker]".toByteArray()) }.isFailure)
        marker.put("lat", 91)
        assertTrue(runCatching { liveMarkers("[$marker]".toByteArray()) }.isFailure)
        marker.put("lat", 30).getJSONArray("photos").put("invalid")
        assertTrue(runCatching { liveMarkers("[$marker]".toByteArray()) }.isFailure)
    }
}
