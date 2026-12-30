package cn.zhaodk.hiking.explore

import kotlin.math.*

typealias LatLon = Pair<Double, Double>

data class MapPin(
    val id: String,
    val point: LatLon,
    val label: String = "",
    val count: Int = 0,
    val badge: Boolean = false,
    val color: Int? = null,
    val waypoint: Boolean = false,
    val endpoint: Boolean = false,
    val avatar: String? = null,
)

data class MapFocus(val center: LatLon, val zoom: Double, val key: Long = System.nanoTime())

data class MapViewport(
    val north: Double,
    val south: Double,
    val west: Double,
    val east: Double,
    val center: LatLon,
    val zoom: Double,
)

internal fun LatLon.valid() = first in -90.0..90.0 && second in -180.0..180.0

// Match HomeWindow. Outward-rounded millidegrees keep raw location samples off the wire.
internal data class Window(val west: Int, val east: Int, val south: Int, val north: Int) {
    val overview
        get() = max(east - west, north - south) > 3000

    val query
        get() = "west=$west&east=$east&south=$south&north=$north&overview=$overview"

    companion object {
        val world = Window(-180000, 180000, -90000, 90000)

        fun from(view: MapViewport): Window {
            val width = view.east - view.west
            val height = view.north - view.south
            if (width <= 0 || width >= 234 || height <= 0 || !(width + height).isFinite())
                return world
            val step = 2.0.pow(floor(log2(max(2.0, max(width, height) * 200)))).toInt()
            fun edge(value: Double, upper: Boolean, limit: Int): Int {
                val unit = value * 1000.0 / step
                return ((if (upper) ceil(unit) else floor(unit)).toInt() * step).coerceIn(
                    -limit,
                    limit,
                )
            }
            return Window(
                edge(view.west, false, 180000),
                edge(view.east, true, 180000),
                edge(view.south, false, 90000),
                edge(view.north, true, 90000),
            )
        }
    }
}

// Measured upward from the collapsed stop. Values and velocities are in dp.
internal class PanelStops(height: Float, header: Float) {
    val list = max(0f, height - header)
    val preview = max(0f, list - height * .44f)

    fun nearest(value: Float) =
        when {
            value >= (preview + list) / 2 -> list
            value > preview / 2 -> preview
            else -> 0f
        }

    fun destination(start: Float, release: Float, velocity: Float): Float {
        val projected = release - velocity * .18f
        return when {
            velocity >= 1400 && start - release >= 24 -> 0f
            velocity <= -1400 && release - start >= 24 -> list
            start < preview && release < preview -> min(preview, nearest(projected))
            start > preview && release > preview -> max(preview, nearest(projected))
            else -> nearest(projected)
        }
    }
}

internal fun tileRow(zoom: Int, y: Int, xyz: Boolean): Int = if (xyz) y else (1 shl zoom) - 1 - y

// Existing navigation accepts List<LatLon>. Retain breaks for reference rendering and deviation
// checks.
class SegmentedTrack(
    val segments: List<List<LatLon>>,
    val versionId: String? = null,
    val title: String? = null,
    val waypoints: List<MapPin> = emptyList(),
) : List<LatLon> by segments.flatten()

private const val MERCATOR_LIMIT = 85.0511287798

private fun Double.mercatorY() =
    asinh(tan(Math.toRadians(coerceIn(-MERCATOR_LIMIT, MERCATOR_LIMIT))))

private fun Double.latitude() = Math.toDegrees(atan(sinh(this)))

internal fun MapViewport.containsPoint(point: LatLon) =
    point.first in south..north &&
        if (west <= east) point.second in west..east
        else point.second >= west || point.second <= east

// Crop the search viewport to the area actually visible above the panel.
internal fun MapViewport.uncovered(height: Float, top: Float, bottom: Float): MapViewport {
    if (height <= 0f || top + bottom >= height) return this
    val y = north.mercatorY()
    val dy = (y - south.mercatorY()) / height
    return copy(north = (y - dy * top).latitude(), south = (y - dy * (height - bottom)).latitude())
}

internal fun focusBounds(
    points: List<LatLon>,
    width: Int,
    height: Int,
    bottom: Int,
    maxZoom: Double = 16.0,
): MapFocus? {
    if (points.isEmpty()) return null
    val west = points.minOf { it.second }
    val east = points.maxOf { it.second }
    val north = points.maxOf { it.first }.mercatorY()
    val south = points.minOf { it.first }.mercatorY()
    val available = max(72, height - 80 - bottom)
    val dx = Math.toRadians(east - west) / max(72, width - 108)
    val dy = (north - south) / available
    val zoom = log2(2 * PI / (256 * max(dx, dy))).coerceIn(2.0, maxZoom)
    val inset = max(0, bottom - 64) * PI / (256 * 2.0.pow(zoom))
    return MapFocus(((north + south) / 2 - inset).latitude() to (east + west) / 2, zoom)
}

internal class BadgeCluster(val point: LatLon, val groups: MutableList<Group>) {
    val id
        get() = groups.first().id

    fun mapPin(): MapPin {
        val count = groups.size
        val first = groups.first()
        if (count > 1) return MapPin(id, point, "$count 处", count, badge = true)
        return MapPin(
            id,
            point,
            first.label,
            badge = true,
            color = if (first.place == null) first.routes.first().color else null,
        )
    }

    fun tightlyGrouped(): Boolean {
        val origin = point.first.mercatorY()
        return groups.all {
            val candidate = it.point ?: return@all true
            hypot(
                candidate.first.mercatorY() - origin,
                Math.toRadians(candidate.second - point.second),
            ) * 6_378_137 < 600
        }
    }
}

// Same 80/145 × 44 pt collision rectangles and order as HomeMapCluster.
internal fun cluster(groups: List<Group>, zoom: Double): List<BadgeCluster> {
    val scale = 2 * PI / (256 * 2.0.pow(zoom))
    val result = mutableListOf<BadgeCluster>()
    for (group in groups) {
        val point = group.point ?: continue
        val y = point.first.mercatorY()
        val near =
            result.firstOrNull {
                val w = if (group.place == null && it.groups.first().place == null) 80 else 145
                abs(Math.toRadians(point.second - it.point.second)) < scale * w &&
                    abs(y - it.point.first.mercatorY()) < scale * 44
            }
        if (near == null) result.add(BadgeCluster(point, mutableListOf(group)))
        else near.groups.add(group)
    }
    return result
}

internal fun isClosedTrail(a: LatLon, b: LatLon): Boolean {
    val dy = Math.toRadians(a.first - b.first)
    val dx = Math.toRadians(a.second - b.second)
    val h =
        sin(dy / 2).pow(2) +
            cos(Math.toRadians(a.first)) * cos(Math.toRadians(b.first)) * sin(dx / 2).pow(2)
    return 12_742_000.0 * asin(sqrt(h.coerceIn(0.0, 1.0))) <= 8.0
}

internal fun durationLabel(seconds: Int, zh: Boolean): String {
    if (seconds <= 0) return "—"
    val minutes = max(1, (seconds / 60.0).roundToInt())
    val hours = minutes / 60
    val rest = minutes % 60
    return listOfNotNull(
            if (hours > 0) (if (zh) "$hours 小时" else "$hours h") else null,
            if (rest > 0) (if (zh) "$rest 分钟" else "$rest min") else null,
        )
        .joinToString(" ")
}

internal fun previewTime(seconds: Int, zh: Boolean): String {
    val minutes = max(1, (seconds / 60.0).roundToInt())
    if (minutes < 60 || minutes % 60 != 30) return durationLabel(seconds, zh)
    return if (zh) "${minutes/60}.5 小时" else "${minutes/60}.5 h"
}

/** Same visible distance and center compensation as HomeMapFrame.rect in Swift. */
internal fun homeFrame(
    point: LatLon,
    meters: Double,
    width: Int,
    height: Int,
    bottom: Int,
): MapFocus {
    val parallel = 40_075_016.686 * cos(Math.toRadians(point.first)).coerceAtLeast(.001)
    val zoom = log2(parallel * max(1, width) / (256 * meters)).coerceIn(2.0, 19.0)
    val top = min(68, height / 3)
    val inset = min(bottom + 24, max(0, height - top - 44))
    val y = point.first.mercatorY() - (inset - top) * PI / (256 * 2.0.pow(zoom))
    return MapFocus(y.latitude().coerceIn(-85.0, 85.0) to point.second, zoom)
}
