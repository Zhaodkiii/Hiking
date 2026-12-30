package cn.zhaodk.hiking.recording

import cn.zhaodk.hiking.explore.MapPin
import cn.zhaodk.hiking.explore.SegmentedTrack
import kotlin.math.*
import org.json.JSONArray
import org.json.JSONObject

/** Store marker names and coordinates only, never other users' route notes or photos. */
internal data class ReferenceInfo(
    val versionId: String? = null,
    val title: String? = null,
    val waypoints: List<MapPin> = emptyList(),
    val reversed: Boolean = false,
) {
    fun reverse() = copy(reversed = !reversed)

    fun encoded(): String =
        JSONObject()
            .put("version", versionId)
            .put("title", title)
            .put("reverse", reversed)
            .put(
                "markers",
                JSONArray().apply {
                    waypoints.forEach { mark ->
                        put(
                            JSONArray().put(mark.point.first).put(mark.point.second).put(mark.label)
                        )
                    }
                },
            )
            .toString()

    companion object {
        fun decode(value: String): ReferenceInfo {
            val obj = JSONObject(value)
            val pins = obj.getJSONArray("markers")
            return ReferenceInfo(
                obj.optString("version").takeIf { it.isNotBlank() },
                obj.optString("title").takeIf { it.isNotBlank() },
                List(pins.length()) { index ->
                    val row = pins.getJSONArray(index)
                    MapPin(
                        "guide:$index",
                        row.getDouble(0) to row.getDouble(1),
                        row.getString(2),
                        waypoint = true,
                    )
                },
                obj.optBoolean("reverse"),
            )
        }
    }
}

internal fun List<Pair<Double, Double>>.referenceInfo(): ReferenceInfo {
    val route = this as? SegmentedTrack ?: return ReferenceInfo()
    return ReferenceInfo(
        route.versionId,
        route.title,
        route.waypoints
            .filter {
                it.point.first in -90.0..90.0 &&
                    it.point.second in -180.0..180.0 &&
                    it.label.isNotBlank()
            }
            .mapIndexed { i, p -> MapPin("guide:$i", p.point, p.label, waypoint = true) },
    )
}

internal data class RouteProgress(
    val traveled: Double,
    val remaining: Double,
    val marker: MapPin?,
    val toMarker: Double?,
    val segmented: Boolean,
)

/**
 * Each continuous part has its own mileage origin. Near a crossing, suppress uncertain guidance.
 */
internal class RouteGuide(private val points: List<TrackPoint>, waypoints: List<MapPin>) {
    private val offsets = DoubleArray(points.size)
    private val lengths = mutableMapOf<Int, Double>()

    private data class Projection(val segment: Int, val meters: Double, val gap: Double)

    private data class Block(
        val indexes: IntRange,
        val south: Double,
        val north: Double,
        val west: Double,
        val east: Double,
    )

    private val blocks = mutableListOf<Block>()
    private val stops: List<Pair<MapPin, Projection>>

    init {
        for (i in 1 until points.size) {
            val a = points[i - 1]
            val b = points[i]
            if (a.segment != b.segment) continue
            offsets[i] = offsets[i - 1] + a.fix.meters(b.fix)
            if (offsets[i] > 0) lengths[b.segment] = offsets[i]
        }
        for (start in 1 until points.size step 64) {
            val last = min(start + 63, points.lastIndex)
            val chunk = points.subList(start - 1, last + 1)
            blocks +=
                Block(
                    start..last,
                    chunk.minOf { it.fix.lat },
                    chunk.maxOf { it.fix.lat },
                    chunk.minOf { it.fix.lon },
                    chunk.maxOf { it.fix.lon },
                )
        }
        stops =
            waypoints
                .mapNotNull { pin ->
                    val hit = match(Fix(pin.point.first, pin.point.second, 0), 4.0)
                    if (hit == null || hit.gap > 35 || pin.label.isBlank()) null else pin to hit
                }
                .sortedBy { it.second.meters }
    }

    private fun match(fix: Fix, tolerance: Double): Projection? {
        if (!fix.valid) return null
        val north = 111195.08
        val east = north * cos(Math.toRadians(fix.lat)).coerceAtLeast(1e-8)
        val hits = ArrayList<Projection>()
        fun wrap(d: Double) = d - 360 * round(d / 360)
        for (block in blocks) {
            if (fix.lat < block.south - 65 / north || fix.lat > block.north + 65 / north) continue
            if (
                block.east - block.west < 180 &&
                    abs(wrap(fix.lon - (block.west + block.east) / 2)) >
                        (block.east - block.west) / 2 + 65 / east
            )
                continue
            for (i in block.indexes) {
                val a = points[i - 1]
                val b = points[i]
                if (a.segment != b.segment) continue
                val x = wrap(fix.lon - a.fix.lon) * east
                val y = (fix.lat - a.fix.lat) * north
                val dx = wrap(b.fix.lon - a.fix.lon) * east
                val dy = (b.fix.lat - a.fix.lat) * north
                val length = dx * dx + dy * dy
                if (length <= 0) continue
                val t = ((x * dx + y * dy) / length).coerceIn(0.0, 1.0)
                val gap = hypot(x - t * dx, y - t * dy)
                if (gap <= 65)
                    hits +=
                        Projection(
                            a.segment,
                            offsets[i - 1] + t * (offsets[i] - offsets[i - 1]),
                            gap,
                        )
            }
        }
        val best = hits.minByOrNull { it.gap } ?: return null
        if (
            hits.any {
                it.gap <= best.gap + tolerance &&
                    (it.segment != best.segment ||
                        abs(it.meters - best.meters) > max(40.0, tolerance * 3))
            }
        )
            return null
        return best
    }

    fun progress(fix: Fix): RouteProgress? {
        if (fix.accuracy !in 0.0..30.0) return null
        val here = match(fix, max(5.0, fix.accuracy)) ?: return null
        if (here.gap > 35 + fix.accuracy) return null
        val end = lengths[here.segment] ?: return null
        val next =
            stops.firstOrNull {
                it.second.segment == here.segment &&
                    it.second.meters > here.meters + max(3.0, fix.accuracy)
            }
        return RouteProgress(
            here.meters,
            max(0.0, end - here.meters),
            next?.first,
            next?.second?.meters?.minus(here.meters),
            lengths.size > 1,
        )
    }
}
