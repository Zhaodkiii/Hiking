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
    val visitor: Boolean = false,
    val mine: Boolean = false,
    val avatarLook: String? = null,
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
internal class PanelStops(height: Float, header: Float, middle: Float? = null) {
    val list = max(0f, height - header)
    val preview = (middle ?: (list - height * .44f)).coerceIn(0f, list)

    fun at(level: Int) = when (level) {
        0 -> 0f
        1 -> preview
        else -> list
    }

    fun levelAt(value: Float) = when (value) {
        0f -> 0
        list -> 2
        else -> 1
    }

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

internal data class DensityCell(val point: LatLon, val routes: Int, val places: Int) {
    val count get() = routes + places

    fun pin(): MapPin {
        val title = if (routes > 0) cn.zhaodk.hiking.core.tr("$routes 条线路", "$routes routes")
            else cn.zhaodk.hiking.core.tr("$places 个地点", "$places places")
        return MapPin("density-$point", point, title, count, badge = true)
    }
}

// Server bins have geographic extents. At national scale several can land under
// one 44dp tap target. Anchor each group at its busiest bin and split it on zoom.
internal fun densityBadges(cells: List<DensityCell>, zoom: Double): List<MapPin> {
    val unit = 2 * PI / (256 * 2.0.pow(zoom))
    val groups = mutableListOf<DensityCell>()
    for (cell in cells.sortedWith(compareByDescending<DensityCell> { it.count }.thenBy { it.point.second }.thenBy { it.point.first })) {
        val y = cell.point.first.mercatorY()
        val i = groups.indexOfFirst {
            abs(Math.toRadians(cell.point.second - it.point.second)) < unit * 118 &&
                abs(y - it.point.first.mercatorY()) < unit * 44
        }
        if (i < 0) groups.add(cell)
        else {
            val prior = groups[i]
            groups[i] = prior.copy(routes = prior.routes + cell.routes, places = prior.places + cell.places)
        }
    }
    return groups.map { it.pin() }
}

internal class BadgeCluster(val point: LatLon, val groups: MutableList<Group>) {
    val id = groups.first().id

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

// Keep the 80/145 × 44 collision rectangles. Network results are distance-sorted
// after a pan, so choose the anchor independently of that order. Preserve the
// original ranking in the choice sheet, where distance is meaningful.
internal fun cluster(groups: List<Group>, zoom: Double): List<BadgeCluster> {
    val scale = 2 * PI / (256 * 2.0.pow(zoom))
    val result = mutableListOf<BadgeCluster>()
    val rank = groups.mapIndexed { index, group -> group.id to index }.toMap()
    val ordered = groups.sortedWith(compareByDescending<Group> { it.place != null }
        .thenByDescending { it.place?.count ?: 0 }
        .thenBy { it.point?.second }.thenBy { it.point?.first }.thenBy { it.id })
    for (group in ordered) {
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
    result.forEach { badge -> badge.groups.sortBy { rank[it.id] } }
    return result
}

internal fun isClosedTrail(a: LatLon, b: LatLon): Boolean = metersBetween(a, b) <= 8.0

internal fun metersBetween(a: LatLon, b: LatLon): Double {
    val dy = Math.toRadians(a.first - b.first)
    val dx = Math.toRadians(a.second - b.second)
    val h =
        sin(dy / 2).pow(2) +
            cos(Math.toRadians(a.first)) * cos(Math.toRadians(b.first)) * sin(dx / 2).pow(2)
    return 12_742_000.0 * asin(sqrt(h.coerceIn(0.0, 1.0)))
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

// Match the iOS 12-point hit strip in projected pixels. Each segment is independent.
internal fun closestTrack(
    point: LatLon,
    zoom: Double,
    tracks: List<Pair<String, List<LatLon>>>,
): String? {
    val originY = point.first.mercatorY()
    var best = (12.0 * 2 * PI / (256 * 2.0.pow(zoom))).pow(2)
    var hit: String? = null
    for ((id, line) in tracks) {
        val first = line.firstOrNull() ?: continue
        var ax = Math.toRadians(first.second - point.second)
        var ay = first.first.mercatorY() - originY
        for (i in 1 until line.size) {
            val b = line[i]
            val bx = Math.toRadians(b.second - point.second)
            val by = b.first.mercatorY() - originY
            val dx = bx - ax
            val dy = by - ay
            val length2 = dx * dx + dy * dy
            val t = if (length2 == 0.0) 0.0 else (-(ax * dx + ay * dy) / length2).coerceIn(0.0, 1.0)
            val x = ax + t * dx
            val y = ay + t * dy
            if (x * x + y * y < best) {
                best = x * x + y * y
                hit = id
            }
            ax = bx
            ay = by
        }
    }
    return hit
}

// As in HomeMapBrowse, server bins represent an extent, never a destination.
// Compensate for the drawer so tapping repeatedly keeps the bin in the visible map.
internal fun densityFocus(point: LatLon, zoom: Double, width: Int, height: Int, bottom: Int): MapFocus {
    val parallel = 40_075_016.686 * cos(Math.toRadians(point.first)).coerceAtLeast(.001)
    val meters = parallel * max(1, width) / (256 * 2.0.pow(zoom))
    return homeFrame(point, (meters / 4).coerceIn(20_000.0, 1_500_000.0), width, height, bottom)
}

// Never zoom out in response to a cluster. Only a genuinely unresolved collision at
// the provider's final zoom needs a chooser (co-located trailheads, for instance).
internal fun BadgeCluster.expansion(
    zoom: Double, maxZoom: Double, width: Int, height: Int, bottom: Int,
): MapFocus? {
    if (groups.size <= 1 || zoom >= maxZoom - .01) return null
    val points = groups.mapNotNull { it.point }
    // The outermost labels can extend 100dp on either side of their anchors.
    // Keep at least 150dp between two anchors so they split at the target zoom.
    val innerWidth = (width - 96).coerceAtLeast(258).coerceAtMost(width)
    val fit = focusBounds(points, innerWidth, height, bottom, maxZoom) ?: return null
    if (fit.zoom > zoom + .1) return fit
    val level = min(zoom + 1, maxZoom)
    return focusBounds(listOf(point), width, height, bottom, level)
}

/** Nearby mini routes should not share a tint. Keep assignments during zoom or a card preview. */
internal class BrowsePalette {
    private val swatches = intArrayOf(
        0xffff9500.toInt(), 0xff007aff.toInt(), 0xffaf52de.toInt(),
        0xffff2d55.toInt(), 0xff30b0c7.toInt(), 0xffa2845e.toInt(),
    )
    private val previous = LinkedHashMap<String, Int>()
    private var shown = emptySet<String>()

    fun assign(routes: List<Pair<String, LatLon>>): Map<String, Int> {
        val active = LinkedHashMap<String, Pair<Int, LatLon>>()
        for ((id, point) in routes) {
            if (id in shown) previous[id]?.let { active[id] = it to point }
        }
        for ((id, point) in routes) {
            if (id in active) continue
            val nearest = DoubleArray(swatches.size) { Double.POSITIVE_INFINITY }
            for ((index, other) in active.values) {
                nearest[index] = min(nearest[index], metersBetween(point, other))
            }
            val index = previous[id]?.takeIf { nearest[it].isInfinite() }
                ?: swatches.indices.maxBy { nearest[it] }
            active[id] = index to point
        }
        shown = active.keys.toSet()
        // Keep a bounded history when a user browses across many regions.
        for ((id, entry) in active) {
            previous.remove(id)
            previous[id] = entry.first
        }
        while (previous.size > max(512, active.size)) previous.remove(previous.keys.first())
        return active.mapValues { swatches[it.value.first] }
    }
}

/** A lone overview bin is a useful first frame only before the user claims the camera.
 * Use the raw backend bin, not a display badge which can merge several distant areas.
 * The 24dp lift and zoom match Harmony's first national overview. */
internal fun initialDensityFocus(
    page: Discovery, existing: MapFocus?, position: LatLon?, interrupted: Boolean,
): MapFocus? {
    if (interrupted || existing != null || position != null || page.routes.isNotEmpty() ||
        page.places.isNotEmpty() || page.cursor.isNotEmpty()) return null
    val bin = page.clusters.singleOrNull() ?: return null
    if (!bin.point.valid() || bin.count <= 0) return null
    val zoom = 10.1
    val y = bin.point.first.mercatorY() - 24 * 2 * PI / (256 * 2.0.pow(zoom))
    return MapFocus(y.latitude() to bin.point.second, zoom)
}

// 46×52 is the footprint of Swift LiveAvatarView. The selected visitor is never clustered.
internal fun groupVisitors(people: List<MapPin>, zoom: Double, selected: String?): List<List<MapPin>> {
    val scale = 2 * PI / (256 * 2.0.pow(zoom))
    val groups = mutableListOf<MutableList<MapPin>>()
    for (pin in people) {
        if (pin.id == selected) continue
        val y = pin.point.first.mercatorY()
        val match = groups.firstOrNull { group ->
            val other = group.first().point
            abs(Math.toRadians(other.second - pin.point.second)) < 46 * scale &&
                abs(other.first.mercatorY() - y) < 52 * scale
        }
        if (match == null) groups.add(mutableListOf(pin)) else match.add(pin)
    }
    people.firstOrNull { it.id == selected }?.let { groups.add(mutableListOf(it)) }
    return groups
}
