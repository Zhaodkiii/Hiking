package cn.zhaodk.hiking.explore

import kotlin.math.*

/** Only the display coordinate system changes. Files, recordings and Django remain WGS84. */
internal fun invertDisplayPoint(display: LatLon, forward: (LatLon) -> LatLon): LatLon {
    var estimate = display
    var best = display
    var error = Double.POSITIVE_INFINITY
    repeat(6) {
        val projected = forward(estimate)
        val dLat = projected.first - display.first
        val dLon = projected.second - display.second
        val residual = max(abs(dLat), abs(dLon))
        if (residual < error) {
            error = residual
            best = estimate
        }
        if (error < 1e-7) return best
        estimate = (estimate.first - dLat) to (estimate.second - dLon)
        if (!estimate.valid()) return best
    }
    return best
}

/**
 * Both renderers use flat Mercator here, but their zoom-zero world widths depend on
 * screen density. Measure the SDK's actual projection instead of assuming a DPI bucket.
 */
internal fun mapZoomOffset(
    start: LatLon, end: LatLon, distancePixels: Int, sdkZoom: Float, overlayTileSize: Int,
): Double? {
    if (!start.valid() || !end.valid() || overlayTileSize <= 0 || distancePixels <= 0) return null
    fun northing(lat: Double) = asinh(tan(Math.toRadians(lat))) / (2 * PI)
    val dx = ((end.second - start.second + 540.0) % 360.0 - 180.0) / 360.0
    val dy = northing(end.first) - northing(start.first)
    val fraction = hypot(dx, dy)
    if (fraction == 0.0) return null
    return (sdkZoom - log2(distancePixels / fraction / overlayTileSize)).takeIf { it in -3.0..3.0 }
}
