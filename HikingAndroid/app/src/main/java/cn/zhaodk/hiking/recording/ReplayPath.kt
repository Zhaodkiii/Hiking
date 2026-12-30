package cn.zhaodk.hiking.recording

import kotlin.math.*

/** Time follows terrain, but distance and grade never span a pause or reception gap. */
internal class ReplayPath(points: List<TrackPoint>) {
    data class Edge(val a: Fix, val b: Fix, val segment: Int, val from: Double, val end: Double)

    data class Pose(
        val point: Pair<Double, Double>,
        val heading: Double,
        val index: Int,
        val height: Double?,
    )

    val edges = mutableListOf<Edge>()
    val length: Double
    val summit: Double?
    val duration: Double
    private val table = DoubleArray(321)
    private val travel: Double
    private val partRanges = mutableMapOf<Int, Pair<Double, Double>>()
    private val summitArrival: Double
    private val summitHold: Double
    val walk: Double

    init {
        var meters = 0.0
        var high = Double.NEGATIVE_INFINITY
        var peak = 0.0
        var partStart = 0.0
        for (i in 1 until points.size) {
            val p = points[i - 1]
            val q = points[i]
            val a = p.fix
            val b = q.fix
            if (p.segment != q.segment || !a.valid || !b.valid || abs(a.lon - b.lon) > 180) continue
            val distance = a.meters(b)
            if (distance <= 0) continue
            if (a.height != null && a.height > high) {
                high = a.height
                peak = meters
            }
            if (edges.lastOrNull()?.segment != p.segment) partStart = meters
            edges += Edge(a, b, p.segment, meters, meters + distance)
            meters += distance
            partRanges[p.segment] = partStart to meters
            if (b.height != null && b.height > high) {
                high = b.height
                peak = meters
            }
        }
        length = meters
        require(length > 0)
        summit = (peak / length).takeIf { it in 0.05..0.95 }
        duration = (6.0 + 4.15 * sqrt(length / 1000)).coerceIn(8.0, 45.0)
        summitHold = if (summit == null) 0.0 else 0.8
        travel = duration - 2.25 - summitHold
        walk = (duration * 0.51).coerceIn(8.0, 10.5)
        for (i in 0 until 320) {
            val t = (i + 0.5) / 320
            val slope = grade(t) ?: 0.0
            val incline = min(0.35, abs(slope) * (if (slope > 0) 0.009 else 0.004))
            val peakEase = summit?.let { max(0.0, 1 - abs(t - it) / 0.045) } ?: 0.0
            table[i + 1] = table[i] + 1 + incline + 1.5 * exp(-min(t, 1 - t) * 45) + peakEase
        }
        val total = table.last()
        for (i in table.indices) table[i] /= total
        summitArrival = summit?.let { seconds(it) } ?: Double.POSITIVE_INFINITY
    }

    fun pose(progress: Double): Pose {
        val target = length * progress.coerceIn(0.0, 1.0)
        var lo = 0
        var hi = edges.lastIndex
        while (lo < hi) {
            val mid = (lo + hi) ushr 1
            if (edges[mid].end <= target) lo = mid + 1 else hi = mid
        }
        val edge = edges[lo]
        val a = edge.a
        val b = edge.b
        val t = ((target - edge.from) / (edge.end - edge.from)).coerceIn(0.0, 1.0)
        val lat = a.lat + (b.lat - a.lat) * t
        val lon = a.lon + (b.lon - a.lon) * t
        val height =
            when {
                a.height != null && b.height != null -> a.height + t * (b.height - a.height)
                t == 0.0 -> a.height
                t == 1.0 -> b.height
                else -> null
            }
        return Pose(
            lat to lon,
            Math.toDegrees(atan2((b.lon - a.lon) * cos(Math.toRadians(lat)), b.lat - a.lat)),
            lo,
            height,
        )
    }

    fun grade(progress: Double): Double? {
        val pose = pose(progress)
        val range = partRanges[edges[pose.index].segment] ?: return null
        val lo = max(range.first + 0.0001, progress * length - 30)
        val hi = min(range.second - 0.0001, progress * length + 30)
        if (hi - lo < 24 || pose.height == null) return null
        val low = pose(lo / length).height ?: return null
        val high = pose(hi / length).height ?: return null
        return (100 * (high - low) / (hi - lo)).takeIf { abs(it) <= 100 }
    }

    private fun seconds(progress: Double): Double {
        val i = progress.coerceIn(0.0, 1.0) * 320
        val lo = i.toInt().coerceAtMost(319)
        return (table[lo] + (i - lo) * (table[lo + 1] - table[lo])) * travel +
            if (progress > (summit ?: 1.0)) summitHold else 0.0
    }

    fun cue(progress: Double) = seconds(progress) / (duration - 2.25) * walk

    fun progress(walkSeconds: Double): Double {
        var moving = walkSeconds / walk * (duration - 2.25)
        if (moving >= summitArrival) {
            if (moving < summitArrival + summitHold) return summit ?: 1.0
            moving -= summitHold
        }
        if (moving >= travel) return 1.0
        val t = max(0.0, moving / travel)
        var lo = 0
        var hi = 320
        while (hi - lo > 1) {
            val mid = (lo + hi) ushr 1
            if (table[mid] <= t) lo = mid else hi = mid
        }
        return (lo + (t - table[lo]) / (table[hi] - table[lo])) / 320
    }

    fun fraction(mark: Mark): Double? {
        if (mark.segment != null && mark.offsetMm != null) {
            val (start, end) = partRanges[mark.segment] ?: return null
            return (start + mark.offsetMm / 1000.0)
                .takeIf { it in start..(end + 0.001) }
                ?.let { min(1.0, it / length) }
        }
        if (mark.lat == null || mark.lon == null) return null
        var closest = 150.0
        var result: Double? = null
        val ratio = cos(Math.toRadians(mark.lat))
        for (edge in edges) {
            val a = edge.a
            val b = edge.b
            val x = (mark.lon - a.lon) * ratio
            val y = mark.lat - a.lat
            val dx = (b.lon - a.lon) * ratio
            val dy = b.lat - a.lat
            val t = ((x * dx + y * dy) / (dx * dx + dy * dy)).coerceIn(0.0, 1.0)
            val distance = hypot(x - dx * t, y - dy * t) * 111_195
            if (distance < closest) {
                closest = distance
                result = (edge.from + t * (edge.end - edge.from)) / length
            }
        }
        return result
    }
}
