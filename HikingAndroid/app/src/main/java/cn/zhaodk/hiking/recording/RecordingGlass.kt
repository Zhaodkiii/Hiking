package cn.zhaodk.hiking.recording

import android.graphics.Bitmap
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.nestedscroll.*
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.tr
import kotlin.math.*
import org.osmdroid.events.*
import org.osmdroid.views.MapView

internal data class MapGlass(
    val card: Color = Color(0xfff5f7f1),
    val thumbnail: ImageBitmap? = null,
)

/** Tint the controls with the currently displayed map. A downsampled image lives only in RAM. */
private fun MapView.material(showPreview: Boolean): MapGlass {
    val factor = 192f / width
    val bitmap =
        Bitmap.createBitmap(
            192,
            (height * factor).roundToInt().coerceIn(32, 600),
            Bitmap.Config.ARGB_8888,
        )
    try {
        val paper = android.graphics.Canvas(bitmap)
        paper.scale(factor, factor)
        draw(paper)
        var red = 0
        var green = 0
        var blue = 0
        var count = 0
        for (y in bitmap.height * 2 / 3 until bitmap.height step 8) for (x in 5..189 step 8) {
            val pixel = bitmap.getPixel(x, y)
            if (android.graphics.Color.alpha(pixel) < 160) continue
            red += android.graphics.Color.red(pixel)
            green += android.graphics.Color.green(pixel)
            blue += android.graphics.Color.blue(pixel)
            count++
        }
        fun component(value: Int) = ((value / count) * .88 + 49).roundToInt().coerceIn(176, 250)
        val color =
            if (count == 0) Frost else Color(component(red), component(green), component(blue))
        val thumb =
            if (showPreview && bitmap.height >= 112)
                Bitmap.createBitmap(bitmap, 15, 16, 127, 92).asImageBitmap()
            else null
        return MapGlass(color, thumb)
    } finally {
        bitmap.recycle()
    }
}

@Composable
internal fun rememberMapGlass(host: MapView?, layer: Int, active: Boolean): MapGlass {
    var material by remember(host, layer) { mutableStateOf(MapGlass()) }
    DisposableEffect(host, layer, active) {
        val map = host ?: return@DisposableEffect onDispose {}
        // Apply the light trail palette to standard base tiles only. Leave overlays and aerial
        // images intact.
        map.mapOverlay.setColorFilter(
            if (layer == 0)
                android.graphics.ColorMatrixColorFilter(
                    floatArrayOf(
                        .8f,
                        .33f,
                        -.13f,
                        0f,
                        3f,
                        -.30f,
                        1.53f,
                        -.23f,
                        0f,
                        -1f,
                        -.20f,
                        .04f,
                        1.16f,
                        0f,
                        -4f,
                        0f,
                        0f,
                        0f,
                        1f,
                        0f,
                    )
                )
            else null
        )
        map.invalidate()
        var initialized = false
        val sample = Runnable {
            if (map.isAttachedToWindow && map.height > 0 && map.width > 0) {
                runCatching { map.material(!active) }
                    .onSuccess {
                        material = it
                        initialized = true
                    }
            }
        }
        val listener =
            object : MapListener {
                private fun schedule(): Boolean {
                    if (!initialized || !active) {
                        map.removeCallbacks(sample)
                        map.postDelayed(sample, 280)
                    }
                    return false
                }

                override fun onScroll(event: ScrollEvent) = schedule()

                override fun onZoom(event: ZoomEvent) = schedule()
            }
        map.addMapListener(listener)
        map.postDelayed(sample, 300)
        map.postDelayed(sample, 1500)
        map.postDelayed(sample, 4000)
        onDispose {
            map.removeMapListener(listener)
            map.removeCallbacks(sample)
        }
    }
    return material
}

@Composable
internal fun RecordingLayerPreview(material: MapGlass, layer: Int, open: () -> Unit) {
    val label = tr("地图图层", "Map layers")
    Surface(
        onClick = open,
        modifier = Modifier.size(80.dp, 58.dp).semantics { contentDescription = label },
        color = material.card,
        shape = RoundedCornerShape(10.dp),
        border = BorderStroke(2.dp, Color.White),
        shadowElevation = 5.dp,
    ) {
        Box(Modifier.fillMaxSize()) {
            material.thumbnail?.let {
                Image(it, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
            }
                ?: Icon(
                    Icons.Default.Layers,
                    null,
                    Modifier.align(Alignment.Center).size(25.dp),
                    tint = Pine,
                )
            Text(
                when (layer) {
                    1 -> tr("卫星", "Satellite")
                    2 -> tr("离线", "Offline")
                    else -> tr("标准", "Standard")
                },
                Modifier.align(Alignment.BottomEnd)
                    .padding(4.dp)
                    .background(Color.White.copy(.73f), CircleShape)
                    .padding(horizontal = 4.dp),
                fontSize = 11.sp,
                lineHeight = 14.sp,
                color = Color.Black,
                fontWeight = FontWeight.SemiBold,
            )
        }
    }
}

@Composable
internal fun RecordingOption(icon: ImageVector, title: String, detail: String, click: () -> Unit) {
    Row(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .clickable(onClick = click)
            .heightIn(min = 46.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Icon(icon, null, Modifier.size(20.dp), tint = Ink)
        Text(
            title,
            Modifier.weight(1f),
            fontSize = 14.sp,
            fontWeight = FontWeight.Medium,
            color = Ink,
        )
        Row(
            Modifier.offset(x = 5.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Text(
                detail,
                Modifier.widthIn(max = 146.dp),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                fontSize = 14.sp,
                fontWeight = FontWeight.Medium,
                color = Ink.copy(.5f),
            )
            Icon(Icons.Default.ChevronRight, null, Modifier.size(16.dp), tint = Ink)
        }
    }
}

/** Let the drawer consume vertical motion before the scroll view, except at its top detent. */
@Composable
internal fun drawerScroll(
    level: Int,
    state: ScrollState,
    change: (Int) -> Unit,
): NestedScrollConnection {
    val threshold = with(LocalDensity.current) { 21.dp.toPx() }
    val apply by rememberUpdatedState(change)
    val current by rememberUpdatedState(level)
    return remember(threshold, state) {
        object : NestedScrollConnection {
            var moved = 0f
            var changed = false

            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                if (source != NestedScrollSource.UserInput || state.value > 0) return Offset.Zero
                if (changed) return Offset(0f, available.y)
                if (available.y < 0 && current == 2 || available.y > 0 && current == 0)
                    return Offset.Zero
                moved += available.y
                if (abs(moved) > threshold) {
                    apply((current + if (moved < 0) 1 else -1).coerceIn(0, 2))
                    changed = true
                }
                return Offset(0f, available.y)
            }

            override suspend fun onPreFling(available: Velocity): Velocity {
                moved = 0f
                changed = false
                return Velocity.Zero
            }
        }
    }
}

@Composable
internal fun RecordingCloseTool(glass: Color, onClose: () -> Unit) {
    val label = tr("收起记录页面", "Close recorder")
    Surface(
        onClick = onClose,
        modifier = Modifier.size(44.dp).semantics { contentDescription = label },
        shape = CircleShape,
        color = glass,
        border = BorderStroke(.5.dp, Color.Black.copy(.22f)),
    ) {
        Canvas(Modifier.fillMaxSize()) {
            val a = Offset(7.3.dp.toPx(), 3.7.dp.toPx())
            val middle = center + Offset(0f, a.y)
            val stroke = 2.1.dp.toPx()
            drawLine(Color.Black, center - a, middle, stroke, StrokeCap.Round)
            drawLine(Color.Black, middle, center + Offset(a.x, -a.y), stroke, StrokeCap.Round)
        }
    }
}
