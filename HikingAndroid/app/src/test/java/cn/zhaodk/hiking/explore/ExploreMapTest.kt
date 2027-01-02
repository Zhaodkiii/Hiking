package cn.zhaodk.hiking.explore

import java.io.File
import java.util.UUID
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ExploreMapTest {
    private fun group(lon: Double) =
        Group(
            Place(
                JSONObject()
                    .put("id", UUID.randomUUID().toString())
                    .put("name", "A")
                    .put("center_lon", lon)
                    .put("center_lat", 27.47)
            ),
            emptyList(),
        )

    @Test
    fun groupingScalesWithMapAndDistinguishesCloseAlternatives() {
        val groups = listOf(group(114.131), group(114.132), group(114.167))
        val far = cluster(groups, 9.0).single()
        assertEquals(3, far.mapPin().count)
        assertFalse(far.tightlyGrouped())
        val close = cluster(groups, 14.0)
        assertEquals(2, close.size)
        assertTrue(close.first().tightlyGrouped())
        assertEquals(groups, close.flatMap { it.groups })
        assertEquals(3, cluster(groups, 18.0).size)
    }

    @Test
    fun changingDistanceOrderDoesNotMoveTheSameCluster() {
        val items = listOf(group(114.131), group(114.167))
        val initial = cluster(items, 9.0).single()
        val reversed = cluster(items.reversed(), 9.0).single()
        assertEquals(initial.mapPin(), reversed.mapPin())
        assertEquals(items.reversed(), reversed.groups)
        val bins = items.map { DensityCell(it.point!!, 2, 1) }
        assertEquals(densityBadges(bins, 9.0), densityBadges(bins.reversed(), 9.0))
    }

    @Test
    fun areaAccountsForPanelAndAntimeridian() {
        val view = MapViewport(45.0, -45.0, 178.0, -178.0, 0.0 to 180.0, 7.0)
        val area = view.uncovered(800f, 40f, 400f)
        assertEquals(0.0, area.south, 1e-7)
        assertTrue(area.containsPoint(10.0 to -179.0))
        assertTrue(area.containsPoint(10.0 to 179.0))
        assertFalse(area.containsPoint(10.0 to 5.0))
        assertFalse(area.containsPoint(-5.0 to 179.0))
    }

    @Test
    fun focusMovesPointAboveDrawerAndBoundsZoom() {
        val focus = focusBounds(listOf(31.5 to 120.0), 380, 720, 360, 15.0)!!
        assertEquals(15.0, focus.zoom, 1e-9)
        assertTrue(focus.center.first < 31.5)
        assertEquals(120.0, focus.center.second, 1e-9)
        assertNull(focusBounds(emptyList(), 380, 720, 250))
    }

    @Test
    fun drawnBoundariesCloseOnceAndPreserveAxisOrder() {
        val points = listOf(30.0 to 118.0, 30.1 to 118.2, 30.8 to 118.8)
        assertEquals(points + points.first(), manualBoundary(points)!!.geometryLines(true).single())
        val closed = points + points.first()
        assertEquals(closed, manualBoundary(closed)!!.geometryLines(true).single())
        assertNull(manualBoundary(emptyList()))
        assertTrue(runCatching { manualBoundary(points.take(2)) }.isFailure)
        assertTrue(runCatching { manualBoundary(points + (91.0 to 2.0)) }.isFailure)
    }

    @Test
    fun onlyAppendExactRangesAndVerifyResumedFiles() {
        assertEquals(12L, resumeOffset(206, "bytes 12-29/30", 12, 30))
        assertEquals(0L, resumeOffset(200, null, 12, 30))
        listOf("bytes 11-29/30", "bytes 12-29/31", "bytes 12-25/30", null).forEach { range ->
            assertTrue(runCatching { resumeOffset(206, range, 12, 30) }.isFailure)
        }
        val file = File.createTempFile("hiking-", ".part")
        try {
            val asset =
                JSONObject()
                    .put("size", 3)
                    .put(
                        "sha256",
                        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
                    )
            file.writeText("ab")
            assertFalse(file.validAsset(asset))
            file.appendText("c")
            assertTrue(file.validAsset(asset))
            file.writeText("abd")
            assertFalse(file.validAsset(asset))
        } finally {
            file.delete()
        }
    }
}
