package cn.zhaodk.hiking.recording

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Surface
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.tr
import coil.compose.AsyncImage
import java.io.File
import kotlin.math.*
import cn.zhaodk.hiking.explore.displayPoint
import org.osmdroid.views.MapView

internal data class ReplayRect(val x: Double, val y: Double, val width: Double, val height: Double)

/** Same 9×5 grid and 97 trail samples as HikingReplayMap.photoPlacement. Coordinates in dp. */
internal fun photoPlacement(
    width: Double,
    height: Double,
    x: Double,
    y: Double,
    samples: List<Pair<Double, Double>>,
): ReplayRect {
    var score = Double.POSITIVE_INFINITY
    var best = ReplayRect(0.0, 0.0, 0.0, 0.0)
    for (fraction in listOf(.58, .49, .4)) {
        val w = min(width * fraction, height * .35)
        val h = w * .65
        for (row in 0..8) {
            val top = 88 + max(0.0, height - 218 - h) * row / 8
            for (column in 0..4) {
                val left = 18 + (width - w - 36) * column / 4
                var penalty = hypot(left + w / 2 - x, top + h / 2 - y) - w * 2
                if (
                    left - 12 < x + 42 &&
                        left + w + 12 > x - 42 &&
                        top - 12 < y + 13 &&
                        top + h + 12 > y - 112
                )
                    penalty += 100_000
                for (point in samples) if (
                    point.first in left - 12..left + w + 12 &&
                        point.second in top - 12..top + h + 12
                )
                    penalty += 500
                if (penalty < score) {
                    score = penalty
                    best = ReplayRect(left, top, w, h)
                }
            }
        }
    }
    return best
}

internal fun jumpHeight(time: Double): Double {
    val flight = ((time - .24) / .58).coerceIn(0.0, 1.0)
    return 4 * flight * (1 - flight)
}

internal fun actorScale(poseTime: Double?, celebration: Double): Double {
    val focus =
        if (poseTime == null) 0.0
        else min(poseTime / .45, (2.65 - poseTime) / .48).coerceIn(0.0, 1.0)
    return 1 + .65 * focus * focus * (3 - 2 * focus) + .2 * min(1.0, celebration * 3)
}

@Composable
internal fun ReplayPhoto(
    host: MapView,
    path: ReplayPath,
    file: String,
    progress: Double,
    age: Double,
) {
    val density = LocalDensity.current.density.toDouble()
    val (feet, rect) =
        remember(host, file, host.width, host.height, density) {
            val projection = host.projection
            fun project(fraction: Double): Pair<Double, Double> {
                val (lat, lon) = path.pose(fraction).point
                val px = projection.toPixels(host.displayPoint(lat, lon), null)
                return px.x / density to px.y / density
            }
            val center = project(progress)
            center to
                photoPlacement(
                    host.width / density,
                    host.height / density,
                    center.first,
                    center.second,
                    (0..96).map { project(it / 96.0) },
                )
        }
    val t = min((age - .92) / .29, (2.39 - age) / .22).coerceIn(0.0, 1.0)
    val ease = 1 - (1 - t).pow(3)
    val cx = feet.first + (rect.x + rect.width / 2 - feet.first) * ease
    val cy = feet.second + (rect.y + rect.height / 2 - feet.second) * ease
    Surface(
        Modifier.offset((cx - rect.width / 2).dp, (cy - rect.height / 2).dp)
            .size(rect.width.dp, rect.height.dp)
            .graphicsLayer {
                scaleX = (.12 + .88 * ease).toFloat()
                scaleY = scaleX
                alpha = ease.toFloat()
            },
        color = Color.White,
        shadowElevation = 9.dp,
        shape = RoundedCornerShape(12.dp),
    ) {
        AsyncImage(
            File(file),
            tr("沿途照片", "Trail photo"),
            Modifier.fillMaxSize().padding(4.dp).clip(RoundedCornerShape(9.dp)),
            contentScale = ContentScale.Crop,
        )
    }
}
