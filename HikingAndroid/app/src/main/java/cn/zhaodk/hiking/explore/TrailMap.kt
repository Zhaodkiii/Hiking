package cn.zhaodk.hiking.explore

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.view.MotionEvent
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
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
import org.osmdroid.views.overlay.Polyline

private fun LatLon.geo() = GeoPoint(first, second)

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

private fun createMap(context: Context): MapView {
    Configuration.getInstance().apply {
        userAgentValue = context.packageName + "/OnTrail (Android)"
        osmdroidBasePath = File(context.cacheDir, "osm").apply { mkdirs() }
        osmdroidTileCache = File(osmdroidBasePath, "tiles").apply { mkdirs() }
    }
    return MapView(context).apply {
        setDestroyMode(false)
        setMultiTouchControls(true)
        setTilesScaledToDpi(true)
        setVerticalMapRepetitionEnabled(false)
        zoomController.setVisibility(CustomZoomButtonsController.Visibility.NEVER)
        mapOverlay.loadingBackgroundColor = 0xfffaf5ed.toInt()
        mapOverlay.loadingLineColor = 0xffdad6ce.toInt()
        controller.setZoom(3.0)
        controller.setCenter(GeoPoint(35.0, 104.0))
    }
}

private class PinOverlay(
    private val pins: List<MapPin>,
    private val location: LatLon?,
    private val portraits: Map<String, Bitmap>,
    private val forest: Boolean,
    private val pin: (String) -> Unit,
    private val tap: (LatLon) -> Unit,
) : Overlay() {
    private data class Hit(val id: String, val x: Float, val y: Float, val width: Float = 0f)

    private val hits = mutableListOf<Hit>()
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
            val pos = projection.toPixels(item.point.geo(), null)
            val x = pos.x.toFloat()
            // HomeMarkerView positions its 44-point hit target immediately above the coordinate.
            val y = pos.y.toFloat() - if (item.badge) 22f * density else 0f
            if (x < -100 || y < -100 || x > map.width + 100 || y > map.height + 100) return@forEach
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

            canvas.save()
            canvas.translate(x, y)
            canvas.scale(density, density)
            if (item.avatar != null) {
                hits += Hit(item.id, x, y)
                paint.style = Paint.Style.FILL
                paint.color = android.graphics.Color.WHITE
                canvas.drawCircle(0f, 0f, 20f, paint)
                paint.color = 0xff006d42.toInt()
                canvas.drawCircle(0f, 0f, 18.5f, paint)
                val avatar = portraits[item.avatar]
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
                canvas.restore()
                return@forEach
            }
            if (item.badge) {
                val half = badge(canvas, item, dark)
                hits += Hit(item.id, x, y, half * density)
                canvas.restore()
                return@forEach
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
                canvas.restore()
                return@forEach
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
                canvas.restore()
                return@forEach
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
            canvas.restore()
        }
        location?.let {
            val pos = projection.toPixels(it.geo(), null)
            paint.style = Paint.Style.FILL
            if (forest) {
                for (i in 1..7) {
                    paint.color = 0x06000000
                    canvas.drawCircle(
                        pos.x.toFloat(),
                        pos.y + 2 * density,
                        (11 + i) * density,
                        paint,
                    )
                }
            } else {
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
            paint.color = if (forest) 0xff1e3c2d.toInt() else 0xff2486fc.toInt()
            canvas.drawCircle(
                pos.x.toFloat(),
                pos.y.toFloat(),
                (if (forest) 8 else 6) * density,
                paint,
            )
        }
    }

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
                tap(it.latitude to it.longitude)
            }
        return true
    }
}

private fun MapView.viewport() =
    MapViewport(
        boundingBox.latNorth,
        boundingBox.latSouth,
        boundingBox.lonWest,
        boundingBox.lonEast,
        mapCenter.latitude to mapCenter.longitude,
        zoomLevelDouble,
    )

private fun MapView.fit(points: List<LatLon>, paddingDp: Int) {
    if (points.isEmpty()) return
    val north = points.maxOf { it.first }
    val south = points.minOf { it.first }
    val east = points.maxOf { it.second }
    val west = points.minOf { it.second }
    if (max(north - south, east - west) < .0002) {
        controller.setZoom(16.0)
        controller.setCenter(points.first().geo())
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

/** All coordinates, geometry files and tile sources are WGS84 / Web Mercator. */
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
) {
    val context = LocalContext.current
    val map =
        remember(context, offline, offlineFile) {
            createMap(context).also { if (offline) it.setUseDataConnection(false) }
        }
    val onClick by rememberUpdatedState(onPin)
    val onPoint by rememberUpdatedState(onTap)
    val onChange by rememberUpdatedState(onWindow)
    val uri = LocalUriHandler.current
    var rasterFailed by remember(map) { mutableStateOf(false) }
    var positioned by remember(map) { mutableStateOf(false) }
    LifecycleResumeEffect(map) {
        map.onResume()
        onPauseOrDispose { map.onPause() }
    }
    LaunchedEffect(map) { onMapReady?.invoke(map) }
    DisposableEffect(map) {
        val report = Runnable { if (map.isAttachedToWindow) onChange(map.viewport()) }
        val listener =
            object : MapListener {
                private fun schedule(): Boolean {
                    map.removeCallbacks(report)
                    map.postDelayed(report, 80)
                    return false
                }

                override fun onScroll(event: ScrollEvent) = schedule()

                override fun onZoom(event: ZoomEvent) = schedule()
            }
        map.addMapListener(listener)
        map.post(report)
        onDispose {
            map.removeCallbacks(report)
            map.removeMapListener(listener)
            map.onDetach()
        }
    }
    LaunchedEffect(map, satellite) {
        if (offline) {
            map.setUseDataConnection(false)
            runCatching { offlineProvider(context, offlineFile ?: context.rasterMap()) }
                .onSuccess { map.tileProvider = it }
                .onFailure { rasterFailed = true }
        } else {
            map.setTileSource(if (satellite) BlueMarble else TileSourceFactory.MAPNIK)
            if (satellite && map.zoomLevelDouble > 8.0) map.controller.setZoom(8.0)
        }
    }
    val paths =
        remember(map, lines, reference, lineColors, dashedReference) {
            val dp = context.resources.displayMetrics.density
            fun stroke(segment: List<LatLon>, color: Int, thickness: Float) =
                Polyline(map).apply {
                    setPoints(segment.map { it.geo() })
                    outlinePaint.color = color
                    outlinePaint.strokeWidth = thickness * dp
                    outlinePaint.strokeCap = Paint.Cap.ROUND
                    setOnClickListener { _, _, _ -> false }
                }
            buildList {
                for (line in reference) if (line.size > 1) {
                    if (dashedReference)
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
                    add(stroke(line, 0xddffffff.toInt(), 6.5f))
                    add(stroke(line, lineColors.getOrNull(index) ?: 0xff129553.toInt(), 4.2f))
                }
            }
        }
    val urls =
        remember(pins) {
            pins
                .mapNotNull { it.avatar?.takeIf { url -> url.startsWith("https://") } }
                .distinct()
                .take(80)
        }
    val portraits = remember(map) { mutableMapOf<String, Bitmap>() }
    LaunchedEffect(map, urls) {
        portraits.keys.retainAll(urls.toSet())
        val permits = Semaphore(4)
        for (url in urls.filterNot { it in portraits }) launch {
            permits.withPermit {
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
    val symbols =
        remember(map, pins, location) {
            PinOverlay(pins, location, portraits, forestLocation, { onClick(it) }, { onPoint(it) })
        }
    LaunchedEffect(map, paths, symbols) {
        map.overlays.clear()
        map.overlays.addAll(paths)
        map.overlays.add(symbols)
        map.invalidate()
    }
    LaunchedEffect(map, focus, follow, if (follow) location else null) {
        if (follow && location != null) {
            map.controller.setCenter(location.geo())
            if (map.zoomLevelDouble < 12) map.controller.setZoom(16.0)
            positioned = true
        } else if (focus != null) {
            map.controller.setZoom(focus.zoom.coerceIn(map.minZoomLevel, map.maxZoomLevel))
            map.controller.setCenter(focus.center.geo())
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
                map.doOnLayout { map.fit(points, fitPadding) }
                positioned = true
            }
        }
    }
    Box(modifier) {
        key(map) { AndroidView(factory = { map }, modifier = Modifier.fillMaxSize()) }
        val source =
            when {
                rasterFailed -> "离线底图不可用"
                offline -> "离线底图"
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
                    .background(Color.White.copy(.82f), RoundedCornerShape(4.dp))
                    .clickable(enabled = !offline) {
                        uri.openUri(
                            if (satellite) "https://www.earthdata.nasa.gov/"
                            else "https://www.openstreetmap.org/copyright"
                        )
                    }
                    .padding(horizontal = 4.dp),
        )
    }
}
