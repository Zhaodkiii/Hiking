package cn.zhaodk.hiking.explore

import kotlin.math.*

internal enum class TileCoverage {
    Full,
    Partial,
    Missing,
    Unknown,
}

/** Trace independent Mercator segments. A bounding box cannot prove coverage of a route. */
internal fun tileCoverage(
    lines: List<List<LatLon>>,
    zooms: IntRange,
    contains: (z: Int, x: Int, y: Int) -> Boolean,
): TileCoverage {
    var found = 0
    var checked = 0
    for (z in zooms) {
        if (z !in 0..22) return TileCoverage.Unknown
        val n = 1 shl z
        val seen = HashSet<Long>()
        for (line in lines) {
            if (line.size < 2) continue
            var ax = Double.NaN
            var ay = Double.NaN
            for (point in line) {
                if (!point.valid() || abs(point.first) > 85.05112878) return TileCoverage.Unknown
                val rawX = n * ((point.second + 180.0) / 360.0)
                val by = n * (1.0 - asinh(tan(Math.toRadians(point.first))) / PI) / 2.0
                if (!ax.isNaN()) {
                    val bx =
                        when {
                            rawX - ax > n / 2.0 -> rawX - n
                            rawX - ax < -n / 2.0 -> rawX + n
                            else -> rawX
                        }
                    val dx = bx - ax
                    val dy = by - ay
                    val sx = if (dx > 0) 1 else -1
                    val sy = if (dy > 0) 1 else -1
                    var x = floor(ax).toInt()
                    var y = floor(ay).toInt()
                    val endX = floor(bx).toInt()
                    val endY = floor(by).toInt()
                    while (true) {
                        if (y !in 0 until n) return TileCoverage.Unknown
                        val column = Math.floorMod(x, n)
                        if (seen.add(y.toLong() * n + column)) {
                            if (checked >= 2048) return TileCoverage.Unknown
                            checked++
                            if (contains(z, column, y)) found++
                            if (found in 1 until checked) return TileCoverage.Partial
                        }
                        if (x == endX && y == endY) break
                        val tx =
                            if (x == endX) Double.POSITIVE_INFINITY else (x + max(0, sx) - ax) / dx
                        val ty =
                            if (y == endY) Double.POSITIVE_INFINITY else (y + max(0, sy) - ay) / dy
                        if (tx <= ty) x += sx
                        if (ty <= tx) y += sy
                    }
                }
                ax = rawX
                ay = by
            }
        }
    }
    return when {
        checked == 0 -> TileCoverage.Unknown
        found == checked -> TileCoverage.Full
        else -> TileCoverage.Missing
    }
}
