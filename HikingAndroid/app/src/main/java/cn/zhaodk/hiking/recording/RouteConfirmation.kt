package cn.zhaodk.hiking.recording

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.tr
import cn.zhaodk.hiking.explore.MapPin
import cn.zhaodk.hiking.explore.TrailMap
import kotlin.math.*
import org.osmdroid.events.*
import org.osmdroid.views.MapView

/** Round down to a readable 1, 2 or 5 per decade. */
internal fun scaleMeters(meters: Double): Double {
    if (!meters.isFinite() || meters <= 0) return 0.0
    val power = 10.0.pow(floor(log10(meters)))
    return power *
        when {
            meters >= power * 5 -> 5
            meters >= power * 2 -> 2
            else -> 1
        }
}

@Composable
internal fun RecordingScale(map: MapView?) {
    if (map == null) return
    val density = LocalDensity.current
    var length by remember(map) { mutableDoubleStateOf(0.0) }
    DisposableEffect(map, density) {
        fun measure() {
            val pixels = with(density) { 130.dp.roundToPx() }
            val x = map.width / 2
            val y = map.height / 2
            if (x <= 0 || y <= 0) return
            val first = map.projection.fromPixels(x, y)
            val last = map.projection.fromPixels(x + pixels, y)
            length =
                Fix(first.latitude, first.longitude, 0)
                    .meters(Fix(last.latitude, last.longitude, 0))
        }
        val watcher =
            object : MapListener {
                override fun onScroll(event: ScrollEvent?): Boolean {
                    measure()
                    return false
                }

                override fun onZoom(event: ZoomEvent?): Boolean {
                    measure()
                    return false
                }
            }
        map.addMapListener(watcher)
        val initial = Runnable { measure() }
        map.post(initial)
        onDispose {
            map.removeCallbacks(initial)
            map.removeMapListener(watcher)
        }
    }
    val unit = scaleMeters(length)
    if (unit <= 0.0) return
    Column(
        Modifier.width((130 * unit / length).dp)
            .background(Frost.copy(alpha = .65f), RoundedCornerShape(4.dp))
    ) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
            Text("0", fontSize = 10.sp, lineHeight = 13.sp, color = Ink)
            Text(
                if (unit >= 1000) "${(unit/1000).toInt()} km" else "${unit.toInt()} m",
                fontSize = 10.sp,
                lineHeight = 13.sp,
                color = Ink,
            )
        }
        Row(Modifier.fillMaxWidth().height(5.dp).border(.5.dp, Ink)) {
            repeat(4) {
                Box(
                    Modifier.weight(1f)
                        .fillMaxHeight()
                        .background(if (it % 2 == 0) Ink else Color.White)
                )
            }
        }
    }
}

internal fun routeDistance(points: List<TrackPoint>): Double {
    var sum = 0.0
    for (i in 1 until points.size) if (points[i - 1].segment == points[i].segment)
        sum += points[i - 1].fix.meters(points[i].fix)
    return sum
}

@Composable
internal fun RouteConfirmation(
    points: List<TrackPoint>,
    replacing: Boolean,
    close: () -> Unit,
    accept: (List<TrackPoint>) -> Unit,
) {
    var reverse by remember { mutableStateOf(false) }
    val preview = remember(points, reverse) { if (reverse) points.reversed() else points }
    val distance = remember(points) { routeDistance(points) }
    BackHandler(onBack = close)
    Box(Modifier.fillMaxSize().background(Mist)) {
        val pins =
            listOf(
                MapPin("first", preview.first().fix.pair(), tr("起点", "Start")),
                MapPin("last", preview.last().fix.pair(), tr("终点", "Finish")),
            )
        TrailMap(
            Modifier.fillMaxSize().padding(bottom = 206.dp),
            reference = remember(preview) { preview.lines() },
            pins = pins,
        )
        RecTool(
            Icons.Default.Close,
            tr("取消", "Cancel"),
            modifier = Modifier.align(Alignment.TopStart).statusBarsPadding().padding(18.dp),
            action = close,
        )
        Column(
            Modifier.align(Alignment.BottomCenter)
                .fillMaxWidth()
                .background(Frost, RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp))
                .navigationBarsPadding()
                .padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(11.dp),
        ) {
            Text(
                tr("线路预览", "Route preview") + " · " + "%.2f km".format(distance / 1000),
                fontSize = 21.sp,
                fontWeight = FontWeight.Bold,
            )
            Text(
                if (replacing)
                    tr(
                        "确认后仅替换参考线，保留本次活动的所有记录。",
                        "Replace only the guide. Your current track stays intact.",
                    )
                else tr("沿参考线行走，偏航时会收到提醒。", "Follow this line and receive off-course alerts."),
                color = Muted,
            )
            RecSwitch(tr("反向跟线", "Reverse direction"), reverse) { reverse = it }
            RecPill(
                if (replacing) tr("确认换线", "Replace route") else tr("开始跟线", "Start following"),
                Modifier.fillMaxWidth(),
                distance > 0,
            ) {
                accept(preview)
            }
        }
    }
}
