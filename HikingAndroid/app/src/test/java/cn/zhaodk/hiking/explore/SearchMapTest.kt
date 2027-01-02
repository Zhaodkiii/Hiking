package cn.zhaodk.hiking.explore

import java.util.UUID
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class SearchMapTest {
    private val area = MapViewport(1.0, -1.0, -1.0, 1.0, 0.0 to 0.0, 10.0)

    private fun place(lon: Double) = Place(
        JSONObject().put("id", UUID.randomUUID().toString())
            .put("name", "Ridge").put("center_lon", lon).put("center_lat", 0.0)
    )

    @Test fun clippedSearchMatchesCrossingSegmentsButNotGapsOrBoundingBoxes() {
        assertTrue(area.intersects(listOf(listOf(0.0 to -2.0, 0.0 to 2.0))))
        assertTrue(area.intersects(listOf(listOf(-2.0 to .8, 3.0 to .8))))
        assertFalse(area.intersects(listOf(
            listOf(-2.0 to 0.0, -1.5 to 0.0), listOf(1.5 to 0.0, 2.0 to 0.0),
        )))
        assertFalse(area.intersects(listOf(listOf(.8 to 3.0, 3.0 to .8))))
        val crossing = listOf(listOf(0.0 to 177.0, 0.0 to -177.0))
        assertFalse(area.intersects(crossing))
        assertTrue(area.copy(west = 179.0, east = -179.0).intersects(crossing))
    }

    @Test fun placeAndRouteResultsStaySeparateAndRespectScope() {
        val place = place(.5)
        val route = Route(JSONObject()
            .put("id", UUID.randomUUID().toString()).put("version_id", UUID.randomUUID().toString())
            .put("version_no", 1).put("destination_id", place.id)
            .put("geometry", JSONObject("""{"type":"LineString","coordinates":[[-2,0],[3,0]]}""")))
        val places = listOf(place, place(4.0))
        val grouped = searchGroups(places, listOf(route), Layer.Mixed, area)
        assertEquals(listOf("place-" + place.id, route.id), grouped.map { it.id })
        assertTrue(grouped.first().routes.isEmpty())
        assertNull(grouped.last().place)
        assertEquals(1, searchGroups(places, listOf(route), Layer.Routes, area).size)
        assertEquals(2, searchGroups(places, listOf(route), Layer.Places, null).size)
    }

    @Test fun tightClustersZoomBeforeOfferingCoincidentAlternatives() {
        val collision = cluster(listOf(.5, .50001).map { Group(place(it), emptyList()) }, 12.0).single()
        assertTrue(collision.tightlyGrouped())
        val zoom = collision.expansion(12.0, 19.0, 402, 874, 174)!!
        assertTrue(zoom.zoom > 12)
        assertTrue(zoom.center.first < 0)
        assertNull(collision.expansion(19.0, 19.0, 402, 874, 174))
        val bin = densityFocus(0.0 to .5, 5.0, 402, 874, 174)
        assertEquals(7.0, bin.zoom, 1e-6)
        assertEquals(.5, bin.center.second, 1e-6)
        assertTrue(bin.center.first < 0)
    }

    @Test fun overviewPaletteKeepsTintsAndReusesTheFarthestColour() {
        val palette = BrowsePalette()
        val badges = (0..5).map { "v$it" to (0.0 to it.toDouble()) }
        val first = palette.assign(badges)
        assertEquals(6, first.values.distinct().size)
        val next = palette.assign(badges.reversed() + ("another" to (0.0 to .1)))
        first.forEach { (key, tint) -> assertEquals(tint, next[key]) }
        assertEquals(first["v5"], next["another"])
    }

    @Test fun initialCameraOnlyUsesAnUnclaimedSingleBackendBin() {
        val wugong = DensityCell(27.47 to 114.13, 4, 2)
        val page = Discovery(clusters = listOf(wugong))
        val focus = initialDensityFocus(page, null, null, false)!!
        assertEquals(10.1, focus.zoom, 1e-8)
        assertEquals(114.13, focus.center.second, 1e-8)
        assertTrue(focus.center.first in 27.44..27.45)
        assertNull(initialDensityFocus(page, focus, null, false))
        assertNull(initialDensityFocus(page, null, 30.0 to 120.0, false))
        assertNull(initialDensityFocus(page, null, null, true))
        assertNull(initialDensityFocus(page.copy(cursor = "more"), null, null, false))
        assertNull(initialDensityFocus(page.copy(clusters = listOf(wugong, wugong)), null, null, false))
        assertNull(initialDensityFocus(Discovery(), null, null, false))
    }

    @Test fun visitorsClusterByFootprintAndSeparateDuringInspection() {
        val pins = listOf(MapPin("a", 27.47 to 114.15), MapPin("b", 27.47 to 114.151))
        assertEquals(1, groupVisitors(pins, 12.0, null).size)
        assertEquals(2, groupVisitors(pins, 12.0, "b").size)
        assertEquals(2, groupVisitors(pins, 18.0, null).size)
        assertEquals(1, groupVisitors(pins.take(1), 12.0, "b").size)
    }
}
