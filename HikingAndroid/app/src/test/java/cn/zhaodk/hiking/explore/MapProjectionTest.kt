package cn.zhaodk.hiking.explore

import kotlin.math.*
import org.junit.Assert.*
import org.junit.Test

class MapProjectionTest {
    @Test
    fun tapRoundTripUsesTheSameLocalForwardTransformAsRendering() {
        fun display(wgs: LatLon): LatLon =
            (wgs.first - 0.003 + sin(wgs.second) * 0.001) to (wgs.second + 0.004 + cos(wgs.first) * 0.002)
        for (point in listOf(27.464 to 114.145, 31.3 to 120.6, 39.9 to 116.4)) {
            val unprojected = invertDisplayPoint(display(point), ::display)
            assertEquals(point.first, unprojected.first, 1e-7)
            assertEquals(point.second, unprojected.second, 1e-7)
        }
    }

    @Test
    fun unshiftedPointsAndOutOfRangeEstimatesStayUnchanged() {
        val edge = 50.0 to 179.999
        assertEquals(edge, invertDisplayPoint(edge) { it })
        assertEquals(edge, invertDisplayPoint(edge) { it.first to it.second - 0.005 })
    }

    @Test
    fun calibrationUsesActualDensityBearingAndWrap() {
        // At SDK zoom 10 with a 512-pixel tile, the span of 1024px is 1/512 world.
        val span = 360.0 / 512
        assertEquals(0.0, mapZoomOffset(30.0 to 179.9, 30.0 to (-180.1 + span), 1024, 10f, 512)!!, 1e-7)
        assertEquals(1.0, mapZoomOffset(30.0 to 0.0, 30.0 to span, 1024, 10f, 1024)!!, 1e-7)
        val north = Math.toDegrees(atan(sinh(2 * PI / 512)))
        assertEquals(0.0, mapZoomOffset(0.0 to 0.0, north to 0.0, 1024, 10f, 512)!!, 1e-7)
        assertNull(mapZoomOffset(0.0 to 0.0, 0.0 to 0.0, 100, 8f, 512))
        assertNull(mapZoomOffset(0.0 to 0.0, 0.0 to 45.0, 0, 8f, 512))
    }
}
