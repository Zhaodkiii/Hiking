package cn.zhaodk.hiking.explore

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Point
import com.amap.api.maps.AMap
import com.amap.api.maps.model.BitmapDescriptorFactory
import com.amap.api.maps.model.LatLng
import com.amap.api.maps.model.Marker
import com.amap.api.maps.model.MarkerOptions
import com.amap.api.maps.model.PolylineOptions
import com.amap.api.maps.model.PolygonOptions
import org.osmdroid.views.overlay.Polygon
import org.osmdroid.views.overlay.Polyline
import org.osmdroid.util.GeoPoint
import org.osmdroid.views.MapView
import kotlin.math.ceil
import kotlin.math.min

internal interface NativeGuidance {
    val deviationSegment: Pair<GeoPoint?, GeoPoint?>
    fun renderGuidance(batch: NativeSymbols, map: MapView)
}

/** The engine owns geographic positions. Pixel projection is only for collision avoidance at rest. */
internal class NativeSymbols(
    private val map: AMap,
    private val dp: Float,
    private val project: (LatLon) -> LatLng,
) {
    private class Entry(val marker: Marker, val style: Any, val half: Float, var pos: LatLng)
    private val entries = mutableMapOf<String?, Entry>()
    private val keep = mutableSetOf<String?>()
    private var offCourse: com.amap.api.maps.model.Polyline? = null
    private var oldPaths: List<Polyline> = emptyList()
    private var oldRegions: List<Polygon> = emptyList()
    private var lines = emptyList<com.amap.api.maps.model.Polyline>()
    private var areas = emptyList<com.amap.api.maps.model.Polygon>()

    fun turn(angle: Float) {
        entries[null]?.marker?.rotateAngle = -angle
    }

    fun deviation(segment: Pair<GeoPoint?, GeoPoint?>?) {
        val a = segment?.first
        val b = segment?.second
        if (a == null || b == null) {
            offCourse?.remove()
            offCourse = null
            return
        }
        val points = listOf(a, b).map { project(it.latitude to it.longitude) }
        val line = offCourse
        if (line == null) {
            offCourse = map.addPolyline(PolylineOptions().addAll(points)
                .color(0xffff9500.toInt()).width(3f * dp).setDottedLine(true).zIndex(5f))
        } else if (line.points != points) line.points = points
    }

    fun pixel(point: LatLon): Point? = map.projection?.toScreenLocation(project(point))

    fun put(id: String?, point: LatLon, style: Any, half: Int, top: Float, bottom: Float,
            angle: Float? = null, draw: (Canvas) -> Float): Float {
        keep += id
        val old = entries[id]
        val pos = project(point)
        if (old != null && old.style == style) {
            if (old.pos != pos) {
                old.marker.position = pos
                old.pos = pos
            }
            if (angle != null) old.marker.rotateAngle = -angle
            return old.half
        }
        val radius = ceil(half * dp).toInt()
        val height = ceil((top + bottom) * dp).toInt()
        val image = Bitmap.createBitmap(radius * 2, height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(image)
        canvas.translate(radius.toFloat(), top * dp)
        canvas.scale(dp, dp)
        val width = draw(canvas)
        val crop = if (width > 0f) min(radius, ceil((width + 7) * dp).toInt()) else radius
        val icon = BitmapDescriptorFactory.fromBitmap(Bitmap.createBitmap(image, radius - crop, 0, crop * 2, height))
        val anchor = top * dp / height
        val marker = old?.marker ?: map.addMarker(MarkerOptions().position(pos).icon(icon)
            .anchor(.5f, anchor).zIndex(if (id == null) 101f else 100f)) ?: return width
        if (old != null) {
            marker.setIcon(icon)
            marker.setAnchor(.5f, anchor)
            if (old.pos != pos) marker.position = pos
        }
        marker.setFlat(angle != null)
        marker.rotateAngle = -(angle ?: 0f)
        marker.setInfoWindowEnable(false)
        marker.setClickable(id != null && !id.startsWith("guide-arrow:"))
        marker.setObject(id)
        entries[id] = Entry(marker, style, width, pos)
        return width
    }

    fun finish() {
        val iterator = entries.iterator()
        while (iterator.hasNext()) {
            val (key, entry) = iterator.next()
            if (key !in keep) {
                entry.marker.remove()
                iterator.remove()
            }
        }
        keep.clear()
    }

    fun geometry(regions: List<Polygon>, paths: List<Polyline>) {
        if (oldRegions !== regions) {
            val previous = areas
            areas = regions.mapNotNull { ring ->
                map.addPolygon(PolygonOptions()
                    .addAll(ring.actualPoints.map { LatLng(it.latitude, it.longitude) })
                    .fillColor(ring.fillPaint.color).strokeColor(ring.outlinePaint.color)
                    .strokeWidth(ring.outlinePaint.strokeWidth))
            }
            previous.forEach { it.remove() }
            oldRegions = regions
        }
        if (oldPaths !== paths) {
            val previous = lines
            lines = paths.mapIndexedNotNull { index, path ->
                val paint = path.outlinePaint
                val points = path.actualPoints.map { LatLng(it.latitude, it.longitude) }
                val line = previous.getOrNull(index)
                if (line != null && line.color == paint.color && line.width == paint.strokeWidth &&
                    line.isDottedLine == (paint.pathEffect != null)) {
                    if (line.points != points) line.points = points
                    line
                } else {
                    val result = map.addPolyline(PolylineOptions().addAll(points)
                        .setDottedLine(paint.pathEffect != null).color(paint.color)
                        .width(paint.strokeWidth).zIndex(1f + index * .001f))
                    line?.remove()
                    result
                }
            }
            previous.drop(paths.size).forEach { it.remove() }
            oldPaths = paths
        }
    }

    fun clear() {
        keep.clear()
        finish()
        geometry(emptyList(), emptyList())
        deviation(null)
    }
}
