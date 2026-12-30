package cn.zhaodk.hiking.recording

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.tr
import java.time.*
import java.time.format.*
import java.util.Locale
import kotlin.math.*

internal val Leaf = Color(0xff91ff6e)
internal val Ink = Color(0xff161d14)
internal val Muted = Color(0xff73766f)
internal val Pine = Color(0xff065d3a)
internal val Mist = Color(0xfff3f3f5)
internal val Frost = Color(0xfafafaf7)
internal val RecBlue = Color(0xff007aff)
internal val RedStop = Color(0xffff3b30)

internal fun dateText(time: Long): String =
    if (time <= 0) "—"
    else
        Instant.ofEpochMilli(time)
            .atZone(ZoneId.systemDefault())
            .format(DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT))

@Composable
internal fun RecordTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme =
            lightColorScheme(
                primary = Pine,
                onPrimary = Color.White,
                background = Color.White,
                surface = Color.White,
                onSurface = Ink,
                onBackground = Ink,
            ),
        content = content,
    )
}

@Composable
internal fun RecTool(
    icon: ImageVector,
    desc: String,
    color: Color = Ink,
    bg: Color = Frost,
    modifier: Modifier = Modifier,
    size: Int = 44,
    action: () -> Unit,
) {
    Surface(
        onClick = action,
        modifier = modifier.size(size.dp),
        shape = CircleShape,
        color = bg,
        border = BorderStroke(0.5.dp, Color.Black.copy(0.1f)),
        shadowElevation = 1.dp,
    ) {
        Box(contentAlignment = Alignment.Center) {
            Icon(icon, desc, Modifier.size((size * 0.54).dp), tint = color)
        }
    }
}

@Composable
internal fun RecPill(
    title: String,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    click: () -> Unit,
) {
    Box(
        modifier
            .height(50.dp)
            .clip(CircleShape)
            .background(if (enabled) Leaf else Mist)
            .clickable(enabled = enabled, onClick = click),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            title,
            fontSize = 17.sp,
            fontWeight = FontWeight.SemiBold,
            color = if (enabled) Ink else Muted,
            maxLines = 1,
        )
    }
}

@Composable
internal fun RecRow(
    icon: ImageVector,
    title: String,
    detail: String = "",
    color: Color = Ink,
    checked: Boolean? = null,
    onClick: () -> Unit,
) {
    Row(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(10.dp))
            .clickable(onClick = onClick)
            .padding(vertical = 10.dp, horizontal = 4.dp)
            .heightIn(min = 28.dp),
        horizontalArrangement = Arrangement.spacedBy(11.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(icon, null, Modifier.size(22.dp), tint = color)
        Text(
            title,
            Modifier.weight(1f),
            fontSize = 16.sp,
            color = color,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
        if (detail.isNotBlank())
            Text(
                detail,
                Modifier.widthIn(max = 126.dp),
                fontSize = 14.sp,
                color = Muted,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        if (checked != null)
            Icon(
                if (checked) Icons.Default.CheckCircle else Icons.Default.RadioButtonUnchecked,
                null,
                Modifier.size(23.dp),
                tint = if (checked) Pine else Muted,
            )
        else Icon(Icons.Default.ChevronRight, null, Modifier.size(20.dp), tint = Color.LightGray)
    }
}

@Composable
internal fun RecSwitch(title: String, checked: Boolean, toggle: (Boolean) -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable { toggle(!checked) }.padding(horizontal = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(title, Modifier.weight(1f), fontSize = 16.sp)
        Switch(checked, onCheckedChange = toggle)
    }
}

@Composable
internal fun Metric(
    value: String,
    label: String,
    modifier: Modifier = Modifier,
    font: Int = 24,
    suffix: String = "",
    weight: FontWeight = FontWeight.Bold,
) {
    Column(
        modifier,
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Row(verticalAlignment = Alignment.Bottom) {
            Text(
                value,
                Modifier.weight(1f, fill = false),
                style = TextStyle(fontFeatureSettings = "tnum"),
                fontWeight = weight,
                fontSize = font.sp,
                maxLines = 1,
                color = Ink,
            )
            if (suffix.isNotBlank())
                Text(
                    suffix,
                    Modifier.padding(start = 2.dp, bottom = 2.dp),
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Bold,
                    color = Ink,
                )
        }
        Text(label, color = Ink.copy(.51f), fontSize = 12.sp, lineHeight = 15.sp, maxLines = 1)
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun RecSheet(
    title: String,
    close: () -> Unit,
    content: @Composable ColumnScope.() -> Unit,
) {
    ModalBottomSheet(
        onDismissRequest = close,
        containerColor = Color.White,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(
            Modifier.fillMaxWidth().imePadding().padding(horizontal = 21.dp).padding(bottom = 20.dp)
        ) {
            Row(
                Modifier.fillMaxWidth().padding(bottom = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(title, Modifier.weight(1f), fontWeight = FontWeight.Bold, fontSize = 22.sp)
                RecTool(
                    Icons.Default.Close,
                    tr("关闭", "Close"),
                    bg = Mist,
                    size = 35,
                    action = close,
                )
            }
            Column(
                Modifier.fillMaxWidth().verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(8.dp),
                content = content,
            )
        }
    }
}

internal class Profile(points: List<TrackPoint>) {
    data class Sample(val x: Double, val z: Double, val start: Boolean)

    val samples = mutableListOf<Sample>()
    var length = 0.0
    val minZ: Double
    val maxZ: Double
    var grade: Double? = null

    init {
        var prior: TrackPoint? = null
        var gap = true
        for (p in points) {
            if (prior?.segment == p.segment) length += prior.fix.meters(p.fix) else gap = true
            prior = p
            val z = p.fix.elevation
            if (z != null) samples.add(Sample(length, z, gap))
            gap = z == null
        }
        minZ = samples.minOfOrNull { it.z } ?: 0.0
        maxZ = samples.maxOfOrNull { it.z } ?: 0.0
        if (!gap && samples.isNotEmpty() && !samples.last().start) {
            val last = samples.last()
            for (i in samples.lastIndex - 1 downTo 0) {
                val first = samples[i]
                if (last.x - first.x >= 30) {
                    grade = 100 * (last.z - first.z) / (last.x - first.x)
                    break
                }
                if (first.start) break
            }
        }
    }
}

@Composable
internal fun AltitudeChart(profile: Profile, compact: Boolean = false, progress: Float? = null) {
    val label = tr("海拔剖面", "Elevation profile")
    Column {
        Row(
            Modifier.fillMaxWidth().height(if (compact) 50.dp else 68.dp).semantics {
                contentDescription = label
            },
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            if (profile.samples.isEmpty()) {
                Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                    Text(tr("暂无海拔数据", "No elevation data yet"), fontSize = 12.sp, color = Muted)
                }
            } else {
                Canvas(Modifier.weight(1f).fillMaxHeight()) {
                    val height = profile.maxZ - profile.minZ
                    val path = Path()
                    for ((meters, z, start) in profile.samples) {
                        val x = (meters / max(1.0, profile.length)).toFloat() * size.width
                        val y =
                            if (height <= 0) size.height / 2
                            else
                                2.dp.toPx() +
                                    ((profile.maxZ - z) / height).toFloat() *
                                        (size.height - 4.dp.toPx())
                        if (start) {
                            path.moveTo(x, y)
                            drawCircle(Pine, 1.dp.toPx(), androidx.compose.ui.geometry.Offset(x, y))
                        } else path.lineTo(x, y)
                    }
                    drawPath(path, Color(0xff337d36), style = Stroke(2.dp.toPx()))
                    if (progress != null) {
                        val x = size.width * progress
                        drawLine(
                            Pine,
                            androidx.compose.ui.geometry.Offset(x, 0f),
                            androidx.compose.ui.geometry.Offset(x, size.height),
                            2.dp.toPx(),
                        )
                    }
                }
                if (!compact)
                    Column(
                        Modifier.fillMaxHeight(),
                        horizontalAlignment = Alignment.End,
                        verticalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text("${profile.maxZ.roundToInt()} m", fontSize = 11.sp)
                        Text("${profile.minZ.roundToInt()} m", fontSize = 11.sp)
                    }
            }
        }
        if (!compact && profile.samples.isNotEmpty()) {
            HorizontalDivider()
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                for (i in 0..2) Text(
                    String.format(Locale.ROOT, "%.2f km", profile.length * i / 2000),
                    fontSize = 11.sp,
                )
            }
        }
    }
}

internal fun Fix.sunset(now: Instant = Instant.now()): String {
    val date = now.plusSeconds((lon * 240).toLong()).atZone(ZoneOffset.UTC).toLocalDate()
    val gamma = 2 * PI * (date.dayOfYear - 1) / date.lengthOfYear()
    val equation =
        229.18 *
            (0.000075 + 0.001868 * cos(gamma) -
                0.032077 * sin(gamma) -
                0.014615 * cos(2 * gamma) -
                0.040849 * sin(2 * gamma))
    val decline =
        0.006918 - 0.399912 * cos(gamma) + 0.070257 * sin(gamma) - 0.006758 * cos(2 * gamma) +
            0.000907 * sin(2 * gamma) - 0.002697 * cos(3 * gamma) + 0.00148 * sin(3 * gamma)
    val phi = Math.toRadians(lat)
    val cosine = (cos(Math.toRadians(90.833)) - sin(phi) * sin(decline)) / (cos(phi) * cos(decline))
    if (cosine !in -1.0..1.0) return "—"
    val min = 720 - 4 * lon - equation + 4 * Math.toDegrees(acos(cosine))
    return date
        .atStartOfDay(ZoneOffset.UTC)
        .plusSeconds((min * 60).toLong())
        .withZoneSameInstant(ZoneId.systemDefault())
        .format(DateTimeFormatter.ofPattern("HH:mm"))
}
