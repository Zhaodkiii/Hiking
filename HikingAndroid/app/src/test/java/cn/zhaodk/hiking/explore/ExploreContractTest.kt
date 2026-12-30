package cn.zhaodk.hiking.explore

import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ExploreContractTest {
    private val placeId = UUID.randomUUID().toString()
    private val routeId = UUID.randomUUID().toString()
    private val versionId = UUID.randomUUID().toString()

    private fun route(meters: Double = 3300.0, id: String = routeId) =
        JSONObject().apply {
            put("id", id)
            put("version_id", versionId)
            put("version_no", 1)
            put("title", "North ridge")
            put("destination_id", placeId)
            put("distance_m", meters)
            put(
                "geometry",
                JSONObject("""{"type":"LineString","coordinates":[[121.1,31.2],[121.2,31.6]]}"""),
            )
        }

    @Test
    fun mapWindowRoundsOutwardAndDropsPreciseSamples() {
        val box =
            MapViewport(31.104771, 30.93325, 120.14222, 120.33078, 31.00871 to 120.21285, 12.0)
        val window = Window.from(box)
        assertTrue(window.west <= box.west * 1000 && window.east >= box.east * 1000)
        assertTrue(window.south <= box.south * 1000 && window.north >= box.north * 1000)
        assertFalse(window.overview)
        assertFalse(window.query.contains("31.00871"))
        assertEquals(window, Window.from(box.copy(west = 120.14223)))
        assertEquals(Window.world, Window.from(box.copy(east = -175.0, west = 175.0)))
        assertTrue(Window.from(box.copy(north = 38.0)).overview)
        assertEquals(Window.world, Window.from(box.copy(east = Double.NaN)))
    }

    @Test
    fun drawerFlicksRespectRestingStops() {
        val stops = PanelStops(800f, 78f)
        assertEquals(722f, stops.list)
        assertEquals(370f, stops.preview)
        assertEquals(stops.preview, stops.destination(0f, 205f, 0f))
        assertEquals(stops.list, stops.destination(0f, 42f, -1500f))
        assertEquals(0f, stops.destination(stops.list, 440f, 1600f))
        assertEquals(stops.preview, stops.destination(stops.list, 710f, 3400f))
        assertEquals(stops.list, stops.destination(stops.list, 715f, 300f))
    }

    @Test
    fun tmsAndXYZHaveOppositeVerticalAxes() {
        assertEquals(1, tileRow(3, 1, true))
        assertEquals(6, tileRow(3, 1, false))
        assertEquals(0, tileRow(0, 0, false))
        assertEquals(4_194_303, tileRow(22, 0, false))
    }

    @Test
    fun geoJsonFlipsAxesOncePreservesGapsAndRejectsInvalidPoints() {
        val lines =
            JSONObject(
                    """{"type":"MultiLineString","coordinates":[[[120,30],[121,30]],[[122,31],[123,31]]]}"""
                )
                .geometryLines()
        assertEquals(2, lines.size)
        assertEquals(30.0 to 120.0, lines.first().first())
        val path = SegmentedTrack(lines)
        assertEquals(4, path.size)
        assertEquals(31.0 to 122.0, path.segments.last().first())
        for (coords in listOf("[[180,91],[0,1]]", "[[0,0]]", "[[1,1],[1,1]]", "[[0,1],[]]")) {
            assertTrue(
                runCatching {
                        JSONObject("""{"type":"LineString","coordinates":$coords}""")
                            .geometryLines()
                    }
                    .isFailure
            )
        }
    }

    @Test
    fun closedBoundaryRetainsHolesAndMultiplePolygons() {
        val polygons =
            JSONObject(
                """{"type":"MultiPolygon","coordinates":[
            [[[0,0],[3,0],[1,4],[0,0]],[[1,1],[2,1],[1.5,2],[1,1]]],
            [[[5,5],[8,5],[6,8],[5,5]]]
        ]}"""
            )
        assertEquals(3, polygons.geometryLines(true).size)
        val open = JSONObject("""{"type":"Polygon","coordinates":[[[0,0],[3,0],[1,4],[2,1]]]}""")
        assertTrue(runCatching { open.geometryLines(true) }.isFailure)
    }

    @Test
    fun mapAndDrawerShareFilterOrderAndCursorDeduplication() {
        val place =
            JSONObject()
                .put("id", placeId)
                .put("name", "Ridge")
                .put("center_lat", 31.5)
                .put("center_lon", 120.8)
        val first =
            JSONObject()
                .put("items", JSONArray().put(route(5000.0)))
                .put("destinations", JSONArray().put(place))
                .put("next_cursor", "abc")
        val next = JSONObject(first.toString())
        next.getJSONArray("items").put(route(10000.0, UUID.randomUUID().toString()))
        next.put("next_cursor", JSONObject.NULL)
        val combined = Discovery.parse(first).extend(Discovery.parse(next))
        assertEquals("", combined.cursor)
        assertEquals(1, combined.places.size)
        assertEquals(2, combined.routes.size)
        val mixed = combined.groups(Layer.Mixed, Distance.All, 2).single()
        assertEquals(31.5 to 120.8, mixed.point)
        assertEquals(10000.0, mixed.routes.first().distance, 0.0)
        assertEquals(2, combined.groups(Layer.Routes, Distance.All, 0).size)
        assertEquals(1, combined.groups(Layer.Places, Distance.All, 0).size)
        assertEquals(
            5000.0,
            combined.groups(Layer.Mixed, Distance.Short, 0).single().routes.single().distance,
            0.0,
        )
        assertEquals(
            10000.0,
            combined.groups(Layer.Mixed, Distance.Medium, 0).single().routes.single().distance,
            0.0,
        )
        assertTrue(combined.groups(Layer.Mixed, Distance.Long, 0).isEmpty())
    }

    private fun manifest(): JSONObject {
        fun file(role: String, path: String) =
            JSONObject()
                .put("file_id", UUID.randomUUID().toString())
                .put("role", role)
                .put("required", true)
                .put("size", 35)
                .put("sha256", "a".repeat(64))
                .put("path", path)
        return JSONObject()
            .put("schema_version", 1)
            .put("route_id", routeId)
            .put("version_id", versionId)
            .put("version_no", 1)
            .put("route", route())
            .put("bbox", JSONArray("[120,30,121,31]"))
            .put(
                "files",
                JSONArray()
                    .put(file("track", "track.geojson"))
                    .put(file("waypoints", "waypoints.json")),
            )
            .put("total_bytes", 70)
    }

    @Test
    fun validateOfflineVersionAndAssetInventoryBeforeUsingFiles() {
        val expected = Route(route())
        assertEquals(2, validateManifest(manifest(), expected).size)
        fun rejected(edit: (JSONObject) -> Unit) {
            val doc = manifest()
            edit(doc)
            assertTrue(runCatching { validateManifest(doc, expected) }.isFailure)
        }
        rejected { it.put("route_id", UUID.randomUUID().toString()) }
        rejected { it.put("version_no", 2) }
        rejected { it.put("total_bytes", 69) }
        rejected { it.getJSONObject("route").put("version_id", UUID.randomUUID().toString()) }
        rejected { it.getJSONArray("bbox").put(1, 130) }
        rejected { it.rows("files").last().put("path", "../outside") }
        rejected { it.rows("files").first().put("sha256", "b".repeat(63)) }
        rejected {
            it.rows("files").last().put("file_id", it.rows("files").first().text("file_id"))
        }
        rejected { it.rows("files").last().put("required", false) }
    }
}
