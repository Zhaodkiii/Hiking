package cn.zhaodk.hiking

import cn.zhaodk.hiking.core.MapRecordingEntry
import cn.zhaodk.hiking.explore.*
import org.junit.Assert.*
import org.junit.Test

class MapPageTest {
    @Test fun sourceRemainsMountedAcrossRecordingAndRoomPresentation() {
        val stack = listOf("room:group", "live:park", "record")
        assertEquals(listOf("messages") + stack, retainedPages("messages", stack))
        assertEquals(listOf("history", "record"), retainedPages("me", listOf("history", "record")))
        assertEquals(listOf("home", "room:teampanel"), retainedPages("home", listOf("room:teampanel")))
    }

    @Test fun recordingHandoffKeepsRouteMetadataAndRejectsStaleAccounts() {
        val path = SegmentedTrack(listOf(listOf(20.0 to 120.0, 20.1 to 120.1)), "version")
        val request = MapRecordingEntry("owner", "room", "title", "plan", false, "park", path)
        assertSame(path, request.forAccount("owner", false)?.reference)
        assertNull(request.forAccount("other", false))
        assertNull(request.forAccount(null, false))
        assertEquals(MapRecordingEntry("owner"), request.forAccount("owner", true))
    }

    @Test fun overlappingBinsSplitOnZoomWithoutLosingCounts() {
        val bins = listOf(
            DensityCell(32.0 to 117.0, 14, 5),
            DensityCell(32.2 to 117.5, 8, 2),
            DensityCell(45.0 to 92.0, 0, 7),
        )
        val overview = densityBadges(bins, 3.0)
        assertEquals(2, overview.size)
        assertEquals(bins.first().point, overview.first().point)
        assertEquals(29, overview.first().count)
        assertEquals(3, densityBadges(bins, 12.0).size)
        assertEquals(bins.sumOf { it.count }, overview.sumOf { it.count })
    }

    @Test fun compassTakesShortArcEvenAfterSeveralRevolutions() {
        assertEquals(2f, bearingDelta(359f, 1f), .01f)
        assertEquals(-2f, bearingDelta(721f, 359f), .01f)
        assertEquals(0f, bearingDelta(-720f, 0f), .01f)
    }
}
