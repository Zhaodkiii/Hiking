package cn.zhaodk.hiking.explore

import java.util.UUID
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject

internal fun JSONObject.text(key: String) = if (isNull(key)) "" else optString(key)

internal fun JSONArray?.objects(): List<JSONObject> =
    if (this == null) emptyList() else (0 until length()).mapNotNull { optJSONObject(it) }

internal fun JSONObject.rows(name: String = "items") = optJSONArray(name).objects()

internal fun JSONObject.coords(prefix: String = "") =
    (optDouble(prefix + "lat") to optDouble(prefix + "lon")).takeIf { it.valid() }

internal fun JSONObject.uuid(field: String) = UUID.fromString(getString(field)).toString()

private fun JSONArray.indices() = 0 until length()

internal fun JSONObject.geometryLines(boundary: Boolean = false): List<List<LatLon>> {
    val points = getJSONArray("coordinates")
    val segments =
        if (boundary)
            when (getString("type")) {
                "Polygon" -> points.indices().map { points.getJSONArray(it) }
                "MultiPolygon" ->
                    points.indices().flatMap { index ->
                        val rings = points.getJSONArray(index)
                        rings.indices().map { rings.getJSONArray(it) }
                    }
                else -> error("无效的地点边界")
            }
        else
            when (getString("type")) {
                "LineString" -> listOf(points)
                "MultiLineString" -> points.indices().map { points.getJSONArray(it) }
                else -> error("无效的轨迹")
            }
    require(segments.isNotEmpty())
    return segments.map { line ->
        val result =
            line.indices().map { i ->
                val point = line.getJSONArray(i)
                (point.getDouble(1) to point.getDouble(0)).also { require(it.valid()) }
            }
        if (boundary) require(result.size >= 4 && result.first() == result.last())
        else require(result.size >= 2 && result.any { it != result.first() })
        result
    }
}

internal enum class Layer(val parameter: String, val label: String) {
    Mixed("mixed", "地点与线路"),
    Places("places", "仅地点"),
    Routes("routes", "仅线路"),
}

internal enum class Distance(val parameter: String, val label: String) {
    All("all", "不限距离"),
    Short("short", "5 公里以内"),
    Medium("medium", "5–10 公里"),
    Long("long", "10 公里以上");

    fun includes(meters: Double) =
        when (this) {
            All -> true
            Short -> meters <= 5000
            Medium -> meters > 5000 && meters <= 10000
            Long -> meters > 10000
        }
}

internal class Route(val json: JSONObject) {
    val id = json.uuid("id")
    val version = json.uuid("version_id")
    val color =
        intArrayOf(
            0xff147c5e.toInt(),
            0xff2864c9.toInt(),
            0xffa54bab.toInt(),
            0xffd5661e.toInt(),
            0xff008996.toInt(),
        )[Math.floorMod(id.hashCode(), 5)]
    val number = json.getInt("version_no")
    val title = json.text("title")
    val placeId = json.text("destination_id").lowercase()
    val placeName = json.text("destination_name")
    val distance = json.optDouble("distance_m", 0.0)
    val ascent = json.optDouble("ascent_m").takeIf { it.isFinite() }?.roundToInt()
    val duration = json.optInt("estimated_duration_s")
    val kilometers = "%.1f km".format(distance / 1000.0)
    val difficulty =
        when (val key = json.text("difficulty")) {
            "easy" -> "简单"
            "moderate" -> "中等"
            "hard" -> "困难"
            "expert" -> "高强度"
            else -> key
        }
    val summary =
        listOfNotNull(difficulty.ifBlank { null }, kilometers, ascent?.let { "爬升 $it m" })
            .joinToString(" · ")
    val preview =
        runCatching { json.optJSONObject("geometry")?.geometryLines() }.getOrNull().orEmpty()
    val waypoints = json.rows("waypoints")
    val photos =
        (waypoints.flatMap { it.rows("photos") } + json.rows("photos")).distinctBy {
            it.text("file_id")
        }
    val elevation =
        json
            .optJSONArray("elevation_profile")
            ?.let { segments ->
                segments.indices().map { i ->
                    segments.optJSONArray(i).objects().mapNotNull { sample ->
                        (sample.optDouble("distance_m") to sample.optDouble("altitude_m")).takeIf {
                            it.first.isFinite() && it.second.isFinite()
                        }
                    }
                }
            }
            .orEmpty()

    fun track(lines: List<List<LatLon>>) =
        SegmentedTrack(
            lines,
            version,
            title,
            waypoints.mapNotNull { mark ->
                mark.coords()?.let {
                    MapPin(mark.text("id"), it, mark.text("name"), waypoint = true)
                }
            },
        )

    fun matches(other: Route) = id == other.id && version == other.version && number == other.number
}

internal class Place(val json: JSONObject) {
    val id = json.uuid("id")
    val name = json.text("name")
    val center = json.coords("center_")
    val count = json.optInt("published_route_count")
    val guide = json.optJSONObject("guide") ?: JSONObject()
    val photos =
        listOf(json.text("cover_photo_url"))
            .plus(
                guide
                    .optJSONArray("photos")
                    ?.let { array -> array.indices().map { array.optString(it) } }
                    .orEmpty()
            )
            .filter { it.startsWith("https://") }
            .distinct()
}

internal data class Group(
    val place: Place?,
    val routes: List<Route>,
    private val anchor: LatLon? = null,
) {
    val id = place?.let { "place-" + it.id } ?: routes.first().id
    val label =
        if (place != null) place.name + if (routes.isNotEmpty()) " · ${routes.size}条" else ""
        else routes.first().kilometers
    val point =
        anchor
            ?: place?.center
            ?: routes.firstNotNullOfOrNull { it.preview.firstOrNull()?.firstOrNull() }
}

internal data class Discovery(
    val routes: List<Route> = emptyList(),
    val places: List<Place> = emptyList(),
    val clusters: List<MapPin> = emptyList(),
    val cursor: String = "",
) {
    fun extend(page: Discovery) =
        Discovery(
            (routes + page.routes).distinctBy { it.id },
            (places + page.places).distinctBy { it.id },
            (clusters + page.clusters).distinctBy { it.id },
            page.cursor,
        )

    fun groups(layer: Layer, distance: Distance, order: Int): List<Group> {
        val candidates = routes.filter { distance.includes(it.distance) }
        val visible =
            when (order) {
                1 -> candidates.sortedBy { it.distance }
                2 -> candidates.sortedByDescending { it.distance }
                else -> candidates
            }
        val index = places.associateBy { it.id }
        val byPlace = visible.groupBy { it.placeId }
        val seen = mutableSetOf<String>()
        return buildList {
            for (route in visible) {
                val place = index[route.placeId]
                if (layer != Layer.Routes && place != null) {
                    if (seen.add(place.id)) add(Group(place, byPlace[place.id].orEmpty()))
                } else if (layer != Layer.Places) add(Group(null, listOf(route)))
            }
            if (layer == Layer.Places || layer == Layer.Mixed && distance == Distance.All) {
                for (place in places) if (seen.add(place.id)) add(Group(place, emptyList()))
            }
        }
    }

    companion object {
        fun parse(json: JSONObject) =
            Discovery(
                json.rows().map { Route(it) },
                json.rows("destinations").map { Place(it) },
                json.rows("clusters").mapNotNull {
                    val point = it.coords() ?: return@mapNotNull null
                    val count = it.optInt("routes")
                    val places = it.optInt("places")
                    val title =
                        if (count > 0) cn.zhaodk.hiking.core.tr("$count 条线路", "$count routes")
                        else cn.zhaodk.hiking.core.tr("$places 个地点", "$places places")
                    MapPin("density-$point", point, title, count + places, badge = true)
                },
                json.text("next_cursor"),
            )
    }
}
