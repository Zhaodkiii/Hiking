package cn.zhaodk.hiking.explore

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.view.MotionEvent
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.graphics.drawable.toBitmap
import androidx.core.view.doOnLayout
import androidx.lifecycle.compose.LifecycleResumeEffect
import coil.imageLoader
import coil.request.CachePolicy
import coil.request.ImageRequest
import cn.zhaodk.hiking.core.tr
import java.io.File
import kotlin.math.abs
import kotlin.math.max
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import org.osmdroid.config.Configuration
import org.osmdroid.events.MapListener
import org.osmdroid.events.ScrollEvent
import org.osmdroid.events.ZoomEvent
import org.osmdroid.tileprovider.tilesource.OnlineTileSourceBase
import org.osmdroid.tileprovider.tilesource.TileSourceFactory
import org.osmdroid.util.BoundingBox
import org.osmdroid.util.GeoPoint
import org.osmdroid.util.MapTileIndex
import org.osmdroid.views.CustomZoomButtonsController
import org.osmdroid.views.MapView
import org.osmdroid.views.overlay.Overlay
import org.osmdroid.views.overlay.Polygon
import org.osmdroid.views.overlay.Polyline

internal fun bearingDelta(from: Float, to: Float) = ((to - from) % 360f + 540f) % 360f - 180f

private fun LatLon.geo(map: MapView) = map.displayPoint(first, second)

private object BlueMarble :
    OnlineTileSourceBase(
        "NASA-GIBS",
        0,
        8,
        256,
        ".jpeg",
        arrayOf(
            "https://gibs.earthdata.nasa.gov/wmts/epsg3857/best/BlueMarble_ShadedRelief/default/GoogleMapsCompatible_Level8/"
        ),
    ) {
    override fun getTileURLString(index: Long): String =
        baseUrl +
            MapTileIndex.getZoom(index) +
            "/" +
            MapTileIndex.getY(index) +
            "/" +
            MapTileIndex.getX(index) +
            ".jpeg"
}

private fun createMap(context: Context, layer: AmapLayer?): MapView {
    Configuration.getInstance().apply {
        userAgentValue = context.packageName + "/OnTrail (Android)"
        osmdroidBasePath = File(context.cacheDir, "osm").apply { mkdirs() }
        osmdroidTileCache = File(osmdroidBasePath, "tiles").apply { mkdirs() }
    }
    return TrailOverlayMap(context, layer).apply {
        if (layer != null) {
            setUseDataConnection(false)
            mapOverlay.isEnabled = false
        }
        setDestroyMode(false)
        setMultiTouchControls(true)
        setTilesScaledToDpi(true)
        setVerticalMapRepetitionEnabled(false)
        zoomController.setVisibility(CustomZoomButtonsController.Visibility.NEVER)
        mapOverlay.loadingBackgroundColor = 0xfffaf5ed.toInt()
        mapOverlay.loadingLineColor = 0xffdad6ce.toInt()
        controller.setZoom(3.0)
        controller.setCenter(displayPoint(35.0, 104.0))
    }
}

private val MapPin.portraitKey: String?
    get() = avatar?.takeIf { it.startsWith("https://") } ?: avatarLook

internal class PinOverlay(
    private val pins: List<MapPin>,
    private val location: LatLon?,
    private val portraits: Map<String, Bitmap>,
    private val forest: Boolean,
    private val bearing: () -> Float?,
    private val recordingDot: Boolean,
    private val pin: (String) -> Unit,
    private val tap: (LatLon) -> Unit,
) : Overlay() {
    private data class Hit(val id: String, val x: Float, val y: Float, val width: Float = 0f)

    private val hits = mutableListOf<Hit>()
    private val teamOffsets = floatArrayOf(0f, 52f, -52f, 104f, -104f)
    private val visitorTip = Path().apply {
        moveTo(-7f, 21f)
        lineTo(0f, 29f)
        lineTo(7f, 21f)
        close()
    }
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { textAlign = Paint.Align.CENTER }
    private val mountain =
        Path().apply {
            moveTo(-9f, 4f)
            lineTo(-4f, -3f)
            lineTo(-1.8f, 0f)
            lineTo(2f, -6f)
            lineTo(9f, 4f)
            close()
        }

    private val direction = Path().apply {
        moveTo(0f, 0f)
        lineTo(-16f, -44f)
        lineTo(16f, -44f)
        close()
    }
    private val beam by lazy {
        android.graphics.LinearGradient(0f, -44f, 0f, 0f, 0x0000bde8, 0xe600bde8.toInt(),
            android.graphics.Shader.TileMode.CLAMP)
    }

    private fun teamBadge(canvas: Canvas, item: MapPin): Float {
        paint.style = Paint.Style.FILL
        paint.isFakeBoldText = false
        paint.textSize = 14f
        val textPaint = android.text.TextPaint(paint)
        val rows = item.label.lines().take(2).map {
            android.text.TextUtils.ellipsize(it, textPaint, 114f, android.text.TextUtils.TruncateAt.END).toString()
        }
        val w = (rows.maxOf { paint.measureText(it) } + 47f) / 2
        paint.color = 0x28000000
        canvas.drawRoundRect(-w - 1f, -16f, w + 1f, 20f, 18f, 18f, paint)
        paint.color = android.graphics.Color.WHITE
        canvas.drawRoundRect(-w, -17f, w, 17f, 17f, 17f, paint)
        paint.color = 0xff5856d6.toInt()
        canvas.drawRoundRect(-w + 1.5f, -15.5f, w - 1.5f, 15.5f, 16f, 16f, paint)
        paint.color = android.graphics.Color.WHITE
        val x = 20f - w
        canvas.drawCircle(x + 4f, -3.6f, 3f, paint)
        canvas.drawRoundRect(x, 1f, x + 10f, 6f, 3f, 3f, paint)
        paint.strokeWidth = 1.2f
        for (style in listOf(Paint.Style.FILL, Paint.Style.STROKE)) {
            paint.style = style
            paint.color = if (style == Paint.Style.FILL) android.graphics.Color.WHITE else 0xff5856d6.toInt()
            canvas.drawCircle(x - 3f, -4f, 4.4f, paint)
            canvas.drawRoundRect(x - 10f, .5f, x + 4f, 8f, 4f, 4f, paint)
        }
        paint.color = android.graphics.Color.WHITE
        paint.style = Paint.Style.FILL
        rows.forEachIndexed { index, row ->
            canvas.drawText(row, 11.5f, if (rows.size == 1) 5f else -3f + index * 16f, paint)
        }
        return w
    }

    private fun badge(canvas: Canvas, item: MapPin, dark: Boolean): Float {
        paint.textSize = 13f
        paint.isFakeBoldText = true
        val title =
            android.text.TextUtils.ellipsize(
                    item.label,
                    android.text.TextPaint(paint),
                    154f,
                    android.text.TextUtils.TruncateAt.END,
                )
                .toString()
        val w = (paint.measureText(title) + (if (item.count > 0) 53 else 44)) / 2
        paint.style = Paint.Style.FILL
        for (pad in 6 downTo 1) {
            paint.color = if (pad > 3) 0x04000000 else 0x08000000
            canvas.drawRoundRect(
                -w - pad,
                -14f - pad,
                w + pad,
                18f + pad,
                16f + pad,
                16f + pad,
                paint,
            )
        }
        paint.color = if (dark) 0xff222222.toInt() else android.graphics.Color.WHITE
        canvas.drawRoundRect(-w, -16f, w, 16f, 16f, 16f, paint)
        paint.color = item.color ?: 0xff34c759.toInt()
        canvas.save()
        canvas.translate(-w + 17, 0f)
        when {
            item.count > 0 -> {
                canvas.translate(5f, 0f)
                canvas.scale(1.46f, 1.46f)
                paint.strokeJoin = Paint.Join.ROUND
                for (shift in listOf(4f, 0f, -4f)) {
                    val path =
                        Path().apply {
                            moveTo(-8f, shift)
                            lineTo(0f, shift - 4f)
                            lineTo(8f, shift)
                            lineTo(0f, shift + 4f)
                            close()
                        }
                    paint.style = Paint.Style.FILL
                    paint.color = 0xff34c759.toInt()
                    canvas.drawPath(path, paint)
                    paint.style = Paint.Style.STROKE
                    paint.strokeWidth = .95f
                    paint.color = if (dark) 0xff222222.toInt() else android.graphics.Color.WHITE
                    canvas.drawPath(path, paint)
                }
            }
            item.color != null -> canvas.drawCircle(0f, 0f, 5f, paint)
            else -> {
                canvas.drawCircle(0f, 0f, 8.5f, paint)
                paint.color = android.graphics.Color.WHITE
                canvas.scale(.74f, .74f)
                canvas.drawPath(mountain, paint)
            }
        }
        canvas.restore()
        paint.style = Paint.Style.FILL
        paint.color = if (dark) android.graphics.Color.WHITE else 0xff202226.toInt()
        canvas.drawText(title, if (item.count > 0) 14.5f else 9f, 4.8f, paint)
        return w
    }

    override fun draw(canvas: Canvas, map: MapView, shadow: Boolean) {
        if (shadow) return
        val density = map.resources.displayMetrics.density
        val dark = map.resources.configuration.uiMode and 48 == 32
        val projection = map.projection
        hits.clear()

        pins.forEach { item ->
            val pos = projection.toPixels(item.point.geo(map), null)
            val x = pos.x.toFloat()
            // HomeMarkerView positions its 44-point hit target immediately above the coordinate.
            val team = item.id.startsWith("nearby:")
            var y = pos.y.toFloat() - when {
                item.visitor -> 29f * density
                item.badge && !team -> 22f * density
                else -> 0f
            }
            val reach = (if (item.badge) 106f else 42f) * density
            if (x < -reach || y < -reach || x > map.width + reach || y > map.height + reach) return@forEach
            // At overview zoom the track must remain legible even on routes with hundreds of
            // markers.
            // The waypoints remain available as the user zooms in and through the list.
            if (
                item.waypoint &&
                    hits.any { abs(it.x - x) < 31 * density && abs(it.y - y) < 31 * density }
            )
                return@forEach
            val showLabel =
                hits.none { abs(it.x - x) < 120 * density && abs(it.y - y) < 40 * density }

            // A public team badge should not obscure a place or a visitor. Offset only
            // its presentation; retain the exact public anchor and update the hit region.
            if (team && !recordingDot && map.mapOrientation == 0f) {
                val origin = y
                for (offset in teamOffsets) {
                    val candidate = origin + offset * density
                    if (candidate !in 24f * density..(map.height - 24f * density)) continue
                    if (hits.none { abs(it.x - x) < max(23f * density, it.width) + 84f * density &&
                        abs(it.y - candidate) < 48f * density }) {
                        y = candidate
                        break
                    }
                }
                if (origin != y) {
                    paint.color = 0x995856d6.toInt()
                    paint.strokeWidth = 1.25f * density
                    canvas.drawLine(x, origin, x, y, paint)
                }
            }
            canvas.save()
            canvas.translate(x, y)
            canvas.scale(density, density)
            canvas.rotate(-map.mapOrientation)
            drawItem(canvas, item, team, showLabel, dark, x, y, density)
            canvas.restore()
        }
        location?.let {
            drawLocation(canvas, projection.toPixels(it.geo(map), null), density, bearing())
        }
    }

    private fun drawItem(canvas: Canvas, item: MapPin, team: Boolean, showLabel: Boolean,
                         dark: Boolean, x: Float, y: Float, density: Float) {
        if (team) {
            val half = teamBadge(canvas, item)
            hits += Hit(item.id, x, y, half * density)
            return
        }
        if (item.visitor) {
            hits += Hit(item.id, x, y)
            paint.style = Paint.Style.FILL
            paint.color = if (item.mine || item.count > 1) 0xff34c759.toInt() else android.graphics.Color.WHITE
            canvas.drawPath(visitorTip, paint)
            canvas.drawCircle(0f, 0f, 23f, paint)
            paint.color = if (item.count > 1) 0xff34c759.toInt() else 0xffd1f2e0.toInt()
            canvas.drawCircle(0f, 0f, 20f, paint)
            val avatar = item.portraitKey?.let { portraits[it] }
            if (item.count > 1 || avatar == null) {
                paint.color = if (item.count > 1) android.graphics.Color.WHITE else 0xff034f36.toInt()
                paint.isFakeBoldText = true
                paint.textSize = if (item.count > 1) 16f else 14f
                val name = item.label
                val limit = name.offsetByCodePoints(0, minOf(2, name.codePointCount(0, name.length)))
                canvas.drawText(if (item.count > 1) item.count.toString() else name.take(limit), 0f, 5f, paint)
            } else {
                val half = minOf(avatar.width, avatar.height) / 2
                val cx = avatar.width / 2
                val cy = avatar.height / 2
                canvas.clipPath(Path().apply { addCircle(0f, 0f, 20f, Path.Direction.CW) })
                canvas.drawBitmap(avatar, android.graphics.Rect(cx-half, cy-half, cx+half, cy+half),
                    RectF(-20f, -20f, 20f, 20f), paint)
            }
            return
        }
        if (item.avatar != null) {
            hits += Hit(item.id, x, y)
            paint.style = Paint.Style.FILL
            paint.color = android.graphics.Color.WHITE
            canvas.drawCircle(0f, 0f, 20f, paint)
            paint.color = 0xff006d42.toInt()
            canvas.drawCircle(0f, 0f, 18.5f, paint)
            val avatar = item.portraitKey?.let { portraits[it] }
            if (avatar == null) {
                paint.isFakeBoldText = true
                paint.textSize = 16f
                paint.color = android.graphics.Color.WHITE
                val letter =
                    if (item.label.isBlank()) "·"
                    else item.label.substring(0, item.label.offsetByCodePoints(0, 1))
                canvas.drawText(letter, 0f, 5f, paint)
            } else {
                val half = minOf(avatar.width, avatar.height) / 2
                val cx = avatar.width / 2
                val cy = avatar.height / 2
                canvas.clipPath(Path().apply { addCircle(0f, 0f, 17f, Path.Direction.CW) })
                canvas.drawBitmap(
                    avatar,
                    android.graphics.Rect(cx - half, cy - half, cx + half, cy + half),
                    RectF(-17f, -17f, 17f, 17f),
                    paint,
                )
            }
            return
        }
        if (item.badge) {
            val half = badge(canvas, item, dark)
            hits += Hit(item.id, x, y, half * density)
            return
        }
        hits += Hit(item.id, x, y)
        if (item.endpoint) {
            paint.style = Paint.Style.FILL
            paint.color = android.graphics.Color.WHITE
            canvas.drawCircle(0f, 0f, 13f, paint)
            paint.color = 0xff204730.toInt()
            canvas.drawCircle(0f, 0f, 11.5f, paint)
            paint.color = android.graphics.Color.WHITE
            val arrow =
                Path().apply {
                    if (item.id == "end") {
                        moveTo(-5f, 7f)
                        lineTo(-5f, -6f)
                        lineTo(6f, -6f)
                        lineTo(6f, 1f)
                        lineTo(-3f, 1f)
                        lineTo(-3f, 7f)
                    } else {
                        moveTo(-7f, 0f)
                        lineTo(6f, -6f)
                        lineTo(0f, 7f)
                        lineTo(-1f, 1f)
                    }
                    close()
                }
            canvas.drawPath(arrow, paint)
            paint.textSize = 11f
            paint.isFakeBoldText = true
            val w = paint.measureText(item.label) / 2 + 6
            paint.color = 0xffe7f1db.toInt()
            canvas.drawRoundRect(-w, -35f, w, -16f, 9f, 9f, paint)
            paint.color = 0xff204730.toInt()
            canvas.drawText(item.label, 0f, -22f, paint)
            return
        }
        if (item.waypoint) {
            paint.style = Paint.Style.FILL
            paint.color = android.graphics.Color.WHITE
            if (item.id.startsWith("finish-")) {
                canvas.drawCircle(0f, 0f, 11f, paint)
                paint.color = android.graphics.Color.BLACK
                canvas.drawRoundRect(-5.4f, -6f, -4f, 6f, .7f, .7f, paint)
                paint.style = Paint.Style.STROKE
                paint.strokeWidth = 1f
                canvas.drawRect(-4f, -5f, 5f, 2.5f, paint)
                paint.style = Paint.Style.FILL
                for (i in 0..2) for (j in 0..2) if ((i + j) % 2 == 0) {
                    canvas.drawRect(
                        -4f + i * 3f,
                        -5f + j * 2.5f,
                        -1f + i * 3f,
                        -2.5f + j * 2.5f,
                        paint,
                    )
                }
            } else {
                canvas.drawCircle(0f, 0f, if (item.color == null) 6f else 5f, paint)
                paint.color = item.color ?: 0xff08705a.toInt()
                canvas.drawCircle(0f, 0f, if (item.color == null) 4f else 3f, paint)
            }
            return
        }
        paint.style = Paint.Style.FILL
        paint.color = 0x22000000
        canvas.drawCircle(0f, 1f, 17f, paint)
        paint.color = android.graphics.Color.WHITE
        canvas.drawCircle(0f, 0f, 16f, paint)
        paint.color = 0xff23ad58.toInt()
        canvas.drawCircle(0f, 0f, 14f, paint)
        paint.color = android.graphics.Color.WHITE
        paint.isFakeBoldText = true
        if (item.count > 0) {
            paint.textSize = if (item.count > 999) 9f else 12f
            canvas.drawText(item.count.toString(), 0f, 4f, paint)
        } else canvas.drawPath(mountain, paint)
        if (showLabel && item.label.isNotBlank()) {
            val label = item.label.take(20)
            paint.isFakeBoldText = false
            paint.textSize = 11f
            paint.strokeWidth = 2f
            paint.style = Paint.Style.STROKE
            canvas.drawText(label, 0f, 29f, paint)
            paint.style = Paint.Style.FILL
            paint.color = 0xff243328.toInt()
            canvas.drawText(label, 0f, 29f, paint)
        }
    }

    private fun drawLocation(canvas: Canvas, pos: android.graphics.Point, density: Float, angle: Float?) {
        paint.style = Paint.Style.FILL
        if (angle != null) {
            canvas.save()
            canvas.translate(pos.x.toFloat(), pos.y.toFloat())
            canvas.scale(density, density)
            canvas.rotate(angle)
            paint.shader = beam
            paint.alpha = 255
            canvas.drawPath(direction, paint)
            paint.shader = null
            canvas.restore()
        } else if (forest) {
            for (i in 1..7) {
                paint.color = 0x06000000
                canvas.drawCircle(
                    pos.x.toFloat(),
                    pos.y + 2 * density,
                    (11 + i) * density,
                    paint,
                )
            }
        } else if (!recordingDot) {
            paint.color = 0x33368aff
            canvas.drawCircle(pos.x.toFloat(), pos.y.toFloat(), 23 * density, paint)
        }
        paint.color = android.graphics.Color.WHITE
        canvas.drawCircle(
            pos.x.toFloat(),
            pos.y.toFloat(),
            (if (forest) 11 else 9) * density,
            paint,
        )
        paint.color = if (forest) 0xff1e3c2d.toInt() else 0xff007aff.toInt()
        canvas.drawCircle(
            pos.x.toFloat(),
            pos.y.toFloat(),
            (if (forest) 8 else if (recordingDot) 7 else 6) * density,
            paint,
        )
    }

    fun click(id: String) = pin(id)
    fun point(pos: LatLon) = tap(pos)

    /** Render the exact same artwork to a texture, never a screen-space canvas, on AMap. */
    fun markers(batch: NativeSymbols, map: MapView) {
        val dp = map.resources.displayMetrics.density
        val dark = map.resources.configuration.uiMode and 48 == 32
        hits.clear()
        for (item in pins) {
            val pos = batch.pixel(item.point) ?: continue
            val x = pos.x.toFloat()
            val team = item.id.startsWith("nearby:")
            val offset = when {
                item.visitor -> -29f
                item.badge && !team -> -22f
                team && !recordingDot && map.mapOrientation == 0f -> teamOffsets.firstOrNull { shift ->
                    val candidate = pos.y + shift * dp
                    candidate in 24f * dp..(map.height - 24f * dp) &&
                        hits.none { abs(it.x - x) < max(23f * dp, it.width) + 84f * dp &&
                            abs(it.y - candidate) < 48f * dp }
                } ?: 0f
                else -> 0f
            }
            val y = pos.y + offset * dp
            if (item.waypoint && hits.any { abs(it.x-x) < 31*dp && abs(it.y-y) < 31*dp }) continue
            val label = !item.badge && !item.waypoint && !item.endpoint && item.avatar == null && !item.visitor &&
                hits.none { abs(it.x - x) < 120 * dp && abs(it.y - y) < 40 * dp }
            val half = when {
                team -> 85
                item.badge -> 112
                item.endpoint -> 60
                label -> (item.label.take(20).length * 6 + 6).coerceIn(25, 126)
                else -> 25
            }
            val top = when {
                team -> max(0f, -offset) + 24f
                item.endpoint -> 38f
                else -> 24f - offset
            }
            val bottom = when {
                team -> max(0f, offset) + 24f
                label -> 36f
                else -> max(1f, 25f + offset)
            }
            val icon = SymbolStyle(item.copy(point=0.0 to 0.0), item.portraitKey?.let { portraits[it] }, dark, label, offset)
            val width = batch.put(item.id, item.point, icon, half, top, bottom) { canvas ->
                if (team && offset != 0f) {
                    paint.color = 0x995856d6.toInt()
                    paint.strokeWidth = 1.25f
                    canvas.drawLine(0f,0f,0f,offset,paint)
                }
                canvas.translate(0f, offset)
                drawItem(canvas, item, team, label, dark, x, y, dp)
                hits.removeAt(hits.lastIndex).width / dp
            }
            hits += Hit(item.id, x, y, width * dp)
        }
        location?.let { fix ->
            val angle = bearing()
            batch.put(null, fix, listOf(forest, recordingDot, angle != null), 25,
                if (angle == null) 25f else 46f, if (angle == null) 25f else 46f, angle) { canvas ->
                drawLocation(canvas, android.graphics.Point(), 1f, angle?.let { 0f })
                0f
            }
        }
        hits.clear()
    }

    private data class SymbolStyle(val item: MapPin, val avatar: Bitmap?, val dark: Boolean,
                                   val label: Boolean, val offset: Float)
    override fun onSingleTapConfirmed(event: MotionEvent, map: MapView): Boolean {
        val range = 23 * map.resources.displayMetrics.density
        val hit =
            hits
                .filter {
                    abs(it.x - event.x) < max(range, it.width) && abs(it.y - event.y) < range
                }
                .minByOrNull { abs(it.x - event.x) + abs(it.y - event.y) }
        if (hit != null) pin(hit.id)
        else
            map.projection.fromPixels(event.x.toInt(), event.y.toInt()).let {
                tap(map.worldPoint(it.latitude, it.longitude))
            }
        return true
    }
}

private fun MapView.viewport(): MapViewport {
    val nw = worldPoint(boundingBox.latNorth, boundingBox.lonWest)
    val se = worldPoint(boundingBox.latSouth, boundingBox.lonEast)
    return MapViewport(nw.first, se.first, nw.second, se.second,
        worldPoint(mapCenter.latitude, mapCenter.longitude), zoomLevelDouble)
}

private class CameraMemory {
    var viewport: MapViewport? = null
    var focus: MapFocus? = null
}

private fun MapView.fit(points: List<LatLon>, paddingDp: Int) {
    if (points.isEmpty()) return
    val projected = points.map { it.geo(this) }
    val north = projected.maxOf { it.latitude }
    val south = projected.minOf { it.latitude }
    val east = projected.maxOf { it.longitude }
    val west = projected.minOf { it.longitude }
    if (max(north - south, east - west) < .0002) {
        controller.setZoom(16.0)
        controller.setCenter(points.first().geo(this))
    } else {
        val padding =
            minOf(width / 4, height / 4, (paddingDp * resources.displayMetrics.density).toInt())
        zoomToBoundingBox(
            BoundingBox(north + .00001, east + .00001, south - .00001, west - .00001),
            false,
            padding,
        )
    }
}

/** All inputs and callbacks stay in WGS84, including on the GCJ-02 basemap. */
@Composable
fun TrailMap(
    modifier: Modifier = Modifier,
    lines: List<List<LatLon>> = emptyList(),
    reference: List<List<LatLon>> = emptyList(),
    pins: List<MapPin> = emptyList(),
    location: LatLon? = null,
    follow: Boolean = false,
    onPin: (String) -> Unit = {},
    onTap: (LatLon) -> Unit = {},
    onWindow: (MapViewport) -> Unit = {},
    focus: MapFocus? = null,
    autoFit: Boolean = true,
    satellite: Boolean = false,
    offline: Boolean = false,
    attributionBottom: Int = 6,
    lineColors: List<Int> = emptyList(),
    offlineFile: File? = null,
    fitPadding: Int = 48,
    forestLocation: Boolean = false,
    dashedReference: Boolean = false,
    onMapReady: ((MapView) -> Unit)? = null,
    boundary: List<List<LatLon>> = emptyList(),
    overlays: List<Overlay> = emptyList(),
    recording: Boolean = false,
    bearing: Float? = null,
    hybrid: Boolean = false,
    attributionInset: (() -> Dp)? = null,
    animateFocus: Boolean = false,
    previewStrokes: Boolean = false,
    onZoomLimit: (Double) -> Unit = {},
) {
    val context = LocalContext.current
    val requested = !offline && MapProvider.enabled(context)
    var failed by remember(context, requested) { mutableStateOf(false) }
    val layer = remember(context, requested, failed) {
        if (requested && !failed) AmapLayer.create(context) { failed = true } else null
    }
    LaunchedEffect(requested, layer) {
        if (requested && layer == null) context.message(tr("高德地图暂不可用，已切回原生底图", "AMap unavailable. Using original map."))
    }
    val memory = remember { CameraMemory() }
    val map = remember(context, layer, offline, offlineFile) {
        createMap(context, layer).also { if (offline) it.setUseDataConnection(false) }
    }
    val onClick by rememberUpdatedState(onPin)
    val onPoint by rememberUpdatedState(onTap)
    val onChange by rememberUpdatedState(onWindow)
    val uri = LocalUriHandler.current
    var rasterFailed by remember(map) { mutableStateOf(false) }
    var positioned by remember(map) { mutableStateOf(false) }
    LifecycleResumeEffect(map) {
        map.onResume()
        layer?.resume()
        onPauseOrDispose {
            layer?.pause()
            map.onPause()
        }
    }
    DisposableEffect(layer) { onDispose { layer?.dispose() } }
    LaunchedEffect(map) { onMapReady?.invoke(map) }
    DisposableEffect(map) {
        val report = Runnable {
            if (map.isAttachedToWindow && map.width > 0) {
                val next = map.viewport()
                memory.viewport = next
                onChange(next)
            }
        }
        val listener =
            object : MapListener {
                private fun schedule(): Boolean {
                    map.removeCallbacks(report)
                    map.postDelayed(report, 80)
                    return false
                }

                override fun onScroll(event: ScrollEvent) = schedule()

                override fun onZoom(event: ZoomEvent): Boolean {
                    if (map.isAnimating) map.publishCamera()
                    return schedule()
                }
            }
        map.addMapListener(listener)
        map.post(report)
        onDispose {
            map.removeCallbacks(report)
            map.removeMapListener(listener)
            if (animateFocus) map.controller.stopAnimation(false)
            map.onDetach()
        }
    }
    LaunchedEffect(map, satellite, hybrid) {
        if (layer != null) {
            layer.style(satellite, hybrid)
        } else if (offline) {
            map.setUseDataConnection(false)
            runCatching { offlineProvider(context, offlineFile ?: context.rasterMap()) }
                .onSuccess { map.tileProvider = it }
                .onFailure { rasterFailed = true }
        } else {
            val source = when {
                hybrid -> TileSourceFactory.OpenTopo
                satellite -> BlueMarble
                else -> TileSourceFactory.MAPNIK
            }
            map.setTileSource(source)
            if (map.zoomLevelDouble > source.maximumZoomLevel)
                map.controller.setZoom(source.maximumZoomLevel.toDouble())
        }
    }
    val zoomLimit by rememberUpdatedState(onZoomLimit)
    LaunchedEffect(map, satellite, hybrid, offline) {
        // The final zoom depends on the active provider and the imported raster source.
        zoomLimit(map.maxZoomLevel)
    }
    val regions = remember(map, boundary) {
        val dp = context.resources.displayMetrics.density
        boundary.filter { it.size >= 3 }.map { ring ->
            Polygon(map).apply {
                points = ring.map { it.geo(map) }
                fillPaint.color = 0x0d34c759
                outlinePaint.apply {
                    color = 0xcc34c759.toInt()
                    strokeWidth = 1.25f * dp
                    strokeCap = Paint.Cap.ROUND
                    strokeJoin = Paint.Join.ROUND
                    pathEffect = android.graphics.DashPathEffect(floatArrayOf(6f * dp, 4f * dp), 0f)
                }
                setOnClickListener { _, _, _ -> false }
            }
        }
    }
    val paths =
        remember(map, lines, reference, lineColors, dashedReference, recording, previewStrokes) {
            val dp = context.resources.displayMetrics.density
            fun stroke(segment: List<LatLon>, color: Int, thickness: Float) =
                Polyline(map).apply {
                    setPoints(segment.map { it.geo(map) })
                    outlinePaint.color = color
                    outlinePaint.strokeWidth = thickness * dp
                    outlinePaint.strokeCap = Paint.Cap.ROUND
                    setOnClickListener { _, _, _ -> false }
                }
            buildList {
                for (line in reference) if (line.size > 1) {
                    if (recording) {
                        add(stroke(line, 0xffffffff.toInt(), 8f))
                        add(stroke(line, 0xff03633b.toInt(), 6f))
                    } else if (dashedReference)
                        add(
                            stroke(line, 0xff8e8e93.toInt(), 5f).apply {
                                outlinePaint.pathEffect =
                                    android.graphics.DashPathEffect(
                                        floatArrayOf(3 * dp, 7 * dp),
                                        0f,
                                    )
                            }
                        )
                    else add(stroke(line, 0xff3479ed.toInt(), 4f))
                }
                for ((index, line) in lines.withIndex()) if (line.size > 1) {
                    val color = lineColors.getOrNull(index) ?: 0xff129553.toInt()
                    when {
                        recording -> add(stroke(line, 0xffff9500.toInt(), 4f))
                        previewStrokes -> {
                            add(stroke(line, 0xf5ffffff.toInt(), 5f))
                            add(stroke(line, (color and 0xffffff) or 0xe6000000.toInt(), 3f))
                        }
                        color ushr 24 <= 0x47 -> add(stroke(line, color, 3f))
                        else -> {
                            add(stroke(line, 0xddffffff.toInt(), 6.5f))
                            add(stroke(line, color, 4.2f))
                        }
                    }
                }
            }
        }
    val urls =
        remember(pins) {
            pins
                .mapNotNull { it.portraitKey }
                .distinct()
                .take(80)
        }
    val portraits = remember(map) { mutableStateMapOf<String, Bitmap>() }
    LaunchedEffect(map, urls) {
        portraits.keys.retainAll(urls.toSet())
        val permits = Semaphore(4)
        for (url in urls.filterNot { it in portraits }) launch {
            permits.withPermit {
                if (!url.startsWith("https://")) {
                    val look = cn.zhaodk.hiking.Look.read(org.json.JSONObject(url))
                    cn.zhaodk.hiking.mapPortrait(context, look)?.let {
                        portraits[url] = it
                        map.invalidate()
                    }
                    return@withPermit
                }
                val request =
                    ImageRequest.Builder(context)
                        .data(url)
                        .size(128)
                        .allowHardware(false)
                        .diskCachePolicy(CachePolicy.DISABLED)
                        .memoryCachePolicy(CachePolicy.DISABLED)
                        .build()
                val picture =
                    (context.imageLoader.execute(request) as? coil.request.SuccessResult)?.drawable
                if (picture != null) {
                    portraits[url] = picture.toBitmap()
                    map.invalidate()
                }
            }
        }
    }
    val heading = remember(map) { Animatable(0f) }
    var hasBearing by remember(map) { mutableStateOf(false) }
    LaunchedEffect(map, bearing) {
        if (bearing == null || !bearing.isFinite()) {
            hasBearing = false
        } else if (!hasBearing) {
            heading.snapTo(bearing)
            hasBearing = true
        } else {
            val turn = bearingDelta(heading.value, bearing)
            if (abs(turn) >= 1.5f)
                heading.animateTo(heading.value + turn, tween(120, easing = LinearEasing)) {
                    map.invalidate()
                }
        }
        map.invalidate()
    }
    val symbols =
        remember(map, pins, location, forestLocation, recording) {
            PinOverlay(pins, location, portraits, forestLocation && !recording,
                { if (hasBearing) heading.value else null }, recording, { onClick(it) }, { onPoint(it) })
        }
    LaunchedEffect(map, regions, paths, overlays, symbols) {
        map.overlays.clear()
        if (layer == null) {
            map.overlays.addAll(regions)
            map.overlays.addAll(paths)
            map.overlays.addAll(overlays)
            map.overlays.add(symbols)
        } else {
            map.overlays.addAll(overlays)
            layer.contents(regions, paths, symbols)
        }
        map.invalidate()
    }
    if (layer != null) LaunchedEffect(layer) {
        launch { snapshotFlow { portraits.toMap() }.collect { layer.refresh() } }
        snapshotFlow { if (hasBearing) heading.value else null }.collect { layer.updateHeading(it) }
    }
    LaunchedEffect(map, focus, follow, if (follow) location else null) {
        val restore = memory.viewport?.takeIf { !positioned && memory.focus == focus }
        memory.focus = focus
        if (follow && location != null) {
            map.controller.setCenter(location.geo(map))
            if (map.zoomLevelDouble < 12) map.controller.setZoom(16.0)
            map.publishCamera()
            positioned = true
        } else if (restore != null) {
            map.controller.setZoom(restore.zoom.coerceIn(map.minZoomLevel, map.maxZoomLevel))
            map.controller.setCenter(restore.center.geo(map))
            map.publishCamera()
            positioned = true
        } else if (focus != null) {
            val zoom = focus.zoom.coerceIn(map.minZoomLevel, map.maxZoomLevel)
            val center = focus.center.geo(map)
            if (animateFocus && map.isLaidOut && (positioned || memory.viewport != null) &&
                android.animation.ValueAnimator.areAnimatorsEnabled()) {
                map.controller.stopAnimation(false)
                if (layer == null || !layer.animate(center, zoom)) {
                    map.controller.animateTo(center, zoom, 340L)
                }
            } else {
                map.controller.setZoom(zoom)
                map.controller.setCenter(center)
                map.publishCamera()
            }
            positioned = true
        }
    }
    LaunchedEffect(
        map,
        autoFit,
        lines.isEmpty(),
        reference.isEmpty(),
        pins.isEmpty(),
        location != null,
    ) {
        if (autoFit && !positioned && focus == null && !follow) {
            val points =
                (lines + reference).flatten() + pins.map { it.point } + listOfNotNull(location)
            if (points.isNotEmpty()) {
                map.doOnLayout {
                    map.fit(points, fitPadding)
                    map.publishCamera()
                }
                positioned = true
            }
        }
    }
    Box(modifier) {
        if (layer != null) {
            key(layer) {
                AndroidView(
                    factory = { layer.view },
                    modifier = Modifier.fillMaxSize(),
                    update = { view ->
                        val inset = (attributionBottom.dp + (attributionInset?.invoke() ?: 0.dp))
                        val pixels = (inset.value * view.resources.displayMetrics.density).toInt()
                        view.doOnLayout { layer.inset(pixels) }
                    },
                )
            }
        }
        key(map) { AndroidView(factory = { map }, modifier = Modifier.fillMaxSize()) }
        if (layer != null) return@Box // Retain the SDK logo and attribution.
        val source =
            when {
                rasterFailed -> "离线底图不可用"
                offline -> "离线底图"
                hybrid -> "© OpenTopoMap · OpenStreetMap, SRTM"
                satellite -> "NASA GIBS · Blue Marble"
                else -> "© OpenStreetMap contributors"
            }
        Text(
            source,
            fontSize = 10.sp,
            color = Color.DarkGray,
            modifier =
                Modifier.align(Alignment.BottomStart)
                    .padding(start = 8.dp, bottom = attributionBottom.dp)
                    .graphicsLayer { translationY = -(attributionInset?.invoke() ?: 0.dp).toPx() }
                    .background(Color.White.copy(.82f), RoundedCornerShape(4.dp))
                    .clickable(enabled = !offline) {
                        uri.openUri(
                            if (hybrid) "https://opentopomap.org/about"
                            else if (satellite) "https://www.earthdata.nasa.gov/"
                            else "https://www.openstreetmap.org/copyright"
                        )
                    }
                    .padding(horizontal = 4.dp),
        )
    }
}
