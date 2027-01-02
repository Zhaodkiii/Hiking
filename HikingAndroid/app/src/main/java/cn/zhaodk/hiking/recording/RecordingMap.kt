package cn.zhaodk.hiking.recording

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.view.MotionEvent
import android.view.ViewConfiguration
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.NearMe
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.*
import cn.zhaodk.hiking.explore.*
import cn.zhaodk.hiking.social.str
import cn.zhaodk.hiking.social.validId
import kotlin.math.*
import kotlinx.coroutines.CancellationException
import org.osmdroid.util.GeoPoint
import org.osmdroid.views.MapView
import org.osmdroid.views.overlay.Overlay

internal enum class RecordingTracking {
    Free, North, Heading;

    fun next() = entries[(ordinal + 1) % entries.size]

    fun title() = when (this) {
        Free -> tr("自由浏览", "Free look")
        North -> tr("北向跟随", "North up")
        Heading -> tr("航向跟随", "Heading up")
    }

    fun bearing(compass: Float?, fix: Fix?, now: Long): Float? {
        if (this == Free) return null
        if (compass != null && compass >= 0 && compass < 360) return compass
        val speed = fix?.speed ?: return null
        if (fix.accuracy !in 0.0..50.0 || speed < .5 || !speed.isFinite() ||
            fix.time - now !in -30_000L..30_000L
        ) return null
        return fix.course?.takeIf { it >= 0.0 && it < 360.0 }?.toFloat()
    }
}

internal fun headingZoom(zoom: Double, widthMeters: Double): Double =
    if (widthMeters <= 0 || !widthMeters.isFinite() || widthMeters in 150.0..250.0) zoom
    else zoom + log2(widthMeters / 200.0)

@Composable
internal fun RecordingCamera(
    host: MapView?,
    mode: RecordingTracking,
    location: Fix?,
    bearing: Float?,
) {
    val rotation = remember(host) { Animatable(0f) }
    val target = if (mode == RecordingTracking.Heading) - (bearing ?: 0f) else 0f
    LaunchedEffect(host, target) {
        if (host == null) return@LaunchedEffect
        val angle = rotation.value
        val delta = bearingDelta(angle, target)
        if (abs(delta) > 0.01f) {
            rotation.animateTo(angle + delta, tween(260)) {
                if (host.isAttachedToWindow) {
                    host.mapOrientation = value % 360f
                    host.publishCamera()
                }
            }
        }
    }
    // Enter heading at a useful walking scale. Later fixes must respect a user's own zoom.
    LaunchedEffect(host, mode, location != null) {
        if (host == null || mode != RecordingTracking.Heading || location == null) return@LaunchedEffect
        withFrameNanos { }
        if (!host.isAttachedToWindow || host.width == 0) return@LaunchedEffect
        val current = host.zoomLevelDouble
        val meters = host.width * 200.0 / host.projection.metersToPixels(200f, location.lat, current)
        val zoom = headingZoom(current, meters).coerceIn(host.minZoomLevel, host.maxZoomLevel)
        if (abs(zoom - current) > .01)
            host.controller.zoomTo(zoom, if (android.animation.ValueAnimator.areAnimatorsEnabled()) 300L else 0L)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun TrackingButton(
    mode: RecordingTracking,
    authorized: Boolean,
    glass: Color,
    select: (RecordingTracking) -> Unit,
) {
    var menu by remember { mutableStateOf(false) }
    val context = LocalContext.current
    fun choose(next: RecordingTracking) {
        menu = false
        if (authorized && next != mode) context.message(next.title())
        select(next)
    }
    Box {
        Box(
            Modifier.size(44.dp).clip(CircleShape).background(glass)
                .border(.5.dp, Color.Black.copy(.1f), CircleShape)
                .combinedClickable(onLongClick = { menu = true }) { choose(mode.next()) }
                .semantics { stateDescription = if (authorized) mode.title() else tr("定位未授权", "Location not authorized") },
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                when {
                    !authorized -> Icons.Default.LocationOff
                    mode == RecordingTracking.Free -> Icons.Outlined.NearMe
                    mode == RecordingTracking.Heading -> Icons.Default.Navigation
                    else -> Icons.Default.NearMe
                },
                if (mode == RecordingTracking.Free) tr("回到我的位置", "Return to my location")
                else tr("地图导航模式", "Map tracking mode"),
                Modifier.size(22.dp), tint = Ink,
            )
        }
        DropdownMenu(menu, { menu = false }) {
            RecordingTracking.entries.forEach { option ->
                DropdownMenuItem(
                    text = { Text(option.title()) },
                    leadingIcon = { if (option == mode) Icon(Icons.Default.Check, null) },
                    onClick = { choose(option) },
                )
            }
        }
    }
}

@Composable
internal fun recordingBoundary(destination: String?, revision: Int?, owner: String): List<List<LatLon>> {
    val context = LocalContext.current.applicationContext
    var rings by remember(destination, revision, owner) { mutableStateOf<List<List<LatLon>>>(emptyList()) }
    LaunchedEffect(destination, revision, owner) {
        if (destination == null || !validId(destination) || owner != Api.userId) return@LaunchedEffect
        try {
            kotlinx.coroutines.withContext(AccountScope(owner)) {
                val row = Api.get("hiking/spatial-catalog/?destinations=$destination")
                    .rows().singleOrNull { it.str("id") == destination } ?: return@withContext
                val descriptor = row.optJSONObject("boundary_object") ?: return@withContext
                rings = RouteStore(context).geometry(destination, descriptor, true)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // A missing or unavailable area is not a recording failure.
        }
    }
    return rings
}

internal data class GuideArrow(val point: LatLon, val angle: Float)

/** Six markers on each continuous reference section. Never connect separate GPX segments. */
internal fun routeArrows(line: List<LatLon>): List<GuideArrow> {
    if (line.size < 2) return emptyList()
    val lengths = DoubleArray(line.size)
    for (i in 1..line.lastIndex) {
        val a = line[i - 1]
        val b = line[i]
        if (abs(a.second - b.second) >= 180) return emptyList()
        lengths[i] = lengths[i - 1] + Fix(a.first, a.second, 0).meters(Fix(b.first, b.second, 0))
    }
    val step = lengths.last() / 7
    if (step <= 0 || !step.isFinite()) return emptyList()
    var i = 1
    return List(6) { marker ->
        val offset = step * (marker + 1)
        while (i < line.lastIndex && lengths[i] < offset) i++
        val t = (offset - lengths[i - 1]) / (lengths[i] - lengths[i - 1])
        val a = line[i - 1]
        val b = line[i]
        val x = b.second - a.second
        val y = b.first - a.first
        val lat = a.first + t * y
        GuideArrow(lat to a.second + t * x, Math.toDegrees(atan2(-y, x * cos(Math.toRadians(lat)))).toFloat())
    }
}

internal fun recordingEndpoints(guide: List<List<LatLon>>): List<MapPin> {
    val paths = guide.filter { it.size > 1 }
    val first = paths.firstOrNull()?.first() ?: return emptyList()
    val last = paths.last().last()
    if (paths.size == 1 && Fix(first.first, first.second, 0).meters(Fix(last.first, last.second, 0)) <= 35)
        return listOf(MapPin("end", first, tr("起终点", "Start / finish"), endpoint = true))
    return listOf(
        MapPin("start", first, tr("起点", "Start"), endpoint = true),
        MapPin("end", last, tr("终点", "Finish"), endpoint = true),
    )
}

internal class RecordingOverlay(
    arrows: List<GuideArrow>,
    private val onPan: () -> Unit,
) : Overlay(), NativeGuidance {
    override val deviationSegment get() = from to target

    override fun renderGuidance(batch: NativeSymbols, map: MapView) {
        var previous: android.graphics.Point? = null
        val dp = map.resources.displayMetrics.density
        for ((index, pair) in points.withIndex()) {
            val point = pair.first.latitude to pair.first.longitude
            val projected = batch.pixel(point) ?: continue
            val last = previous
            if (last != null && hypot((projected.x-last.x).toDouble(), (projected.y-last.y).toDouble()) < 28*dp) continue
            previous = projected
            batch.put("guide-arrow:$index", point, "arrow", 8, 8f, 8f, pair.second) { canvas ->
                canvas.drawPath(arrow, brush)
                0f
            }
        }
    }

    private val deviation = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeWidth = 3f
        color = 0xffff9500.toInt()
        pathEffect = android.graphics.DashPathEffect(floatArrayOf(5f, 5f), 0f)
    }
    var from: GeoPoint? = null
    var target: GeoPoint? = null
    private val points = arrows.map { GeoPoint(it.point.first, it.point.second) to it.angle }
    private val arrow = Path().apply {
        moveTo(-3f, -5f)
        lineTo(3f, 0f)
        lineTo(-3f, 5f)
    }
    private val brush = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
        strokeWidth = 2.5f
        color = android.graphics.Color.WHITE
    }
    private var x = 0f
    private var y = 0f
    private var watching = false

    override fun onTouchEvent(event: MotionEvent, mapView: MapView): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                watching = true
                x = event.x
                y = event.y
            }
            MotionEvent.ACTION_MOVE -> {
                if (watching && event.pointerCount == 1 &&
                    hypot(event.x - x, event.y - y) > ViewConfiguration.get(mapView.context).scaledTouchSlop
                ) {
                    watching = false
                    onPan()
                }
            }
            MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> watching = false
        }
        return false
    }

    override fun draw(canvas: Canvas, mapView: MapView, shadow: Boolean) {
        if (shadow || (mapView as? TrailOverlayMap)?.amap != null) return
        val dp = mapView.resources.displayMetrics.density
        val projection = mapView.projection
        val start = from
        val end = target
        if (start != null && end != null) {
            val a = projection.toPixels(mapView.displayPoint(start.latitude, start.longitude), null)
            val b = projection.toPixels(mapView.displayPoint(end.latitude, end.longitude), null)
            val save = canvas.save()
            canvas.scale(dp, dp)
            canvas.drawLine(a.x / dp, a.y / dp, b.x / dp, b.y / dp, deviation)
            canvas.restoreToCount(save)
        }
        var previous: android.graphics.Point? = null
        for ((geo, angle) in points) {
            val p = projection.toPixels(mapView.displayPoint(geo.latitude, geo.longitude), null)
            if (previous != null && hypot((p.x - previous.x).toDouble(), (p.y - previous.y).toDouble()) < 28 * dp) continue
            previous = p
            val save = canvas.save()
            canvas.translate(p.x.toFloat(), p.y.toFloat())
            canvas.scale(dp, dp)
            canvas.rotate(angle)
            canvas.drawPath(arrow, brush)
            canvas.restoreToCount(save)
        }
    }
}

internal fun routeDistanceText(meters: Double): String =
    if (meters >= 1000) "%.1f km".format(meters / 1000) else "${meters.coerceAtLeast(0.0).roundToInt()} m"

@Composable
internal fun RecordingGuidance(
    info: ReferenceInfo,
    status: String,
    stale: Boolean,
    progress: RouteProgress?,
    glass: Color,
    action: () -> Unit,
) {
    val meters = status.filter(Char::isDigit).toDoubleOrNull() ?: 0.0
    if (!stale && status.startsWith("已偏离")) {
        val alert = Color(0xff8c2e04)
        val shape = RoundedCornerShape(16.dp)
        Row(
            Modifier.clip(shape).background(Color(0xfffff0d6)).border(1.dp, alert.copy(.24f), shape)
                .clickable(onClick = action).heightIn(min = 46.dp).padding(horizontal = 11.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp),
        ) {
            Icon(Icons.Default.Warning, null, Modifier.size(18.dp), tint = alert)
            Text(tr("偏离参考线约 ${meters.toInt()} 米", "About ${meters.toInt()} m off route"), color = alert, fontWeight = FontWeight.Bold, fontSize = 15.sp)
            Text(tr("查看线路", "Show route"), Modifier.background(Color.White, CircleShape).padding(horizontal = 9.dp, vertical = 6.dp), color = alert, fontWeight = FontWeight.Bold, fontSize = 12.sp)
        }
        return
    }
    Row(
        Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(glass)
            .clickable(onClick = action).padding(horizontal = 12.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(Icons.Default.Flag, null, Modifier.size(20.dp), tint = Pine)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            val marker = progress?.marker
            val distance = progress?.toMarker
            val label = if (!stale && marker != null && distance != null)
                tr("前方 ", "Ahead ") + routeDistanceText(distance) + " · " + marker.label
            else info.title ?: tr("参考线路", "Reference route")
            Text(label, fontSize = 17.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            val subtitle = when {
                stale -> tr("等待准确定位", "Waiting for an accurate fix")
                status.startsWith("距线路") -> tr("尚未到达线路 · 距线路约 ", "Approaching · ") + routeDistanceText(meters)
                status == "定位信号弱" -> tr("定位精度不足，暂停偏航判断", "Poor GPS accuracy. Guidance paused.")
                status.isBlank() -> tr("等待可靠定位", "Waiting for a reliable fix")
                progress == null -> tr("暂无法判断所在路段", "Unable to identify section")
                else -> (if (info.reversed) tr("反向 · ", "Reverse · ") else "") +
                    (if (progress.segmented) tr("本段剩余 ", "Left in section ") else tr("剩余 ", "Remaining ")) +
                    routeDistanceText(progress.remaining)
            }
            Text(subtitle, color = Muted, fontSize = 15.sp, lineHeight = 18.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Icon(Icons.Default.ChevronRight, null, Modifier.size(16.dp), tint = Muted)
    }
}
