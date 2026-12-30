package cn.zhaodk.hiking.recording

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.tr
import cn.zhaodk.hiking.explore.*
import kotlin.math.roundToInt

private fun List<List<Fix>>.previewLines(): List<List<Pair<Double, Double>>> = map { part ->
    // Bound projection cost while dragging sliders without losing the two exact endpoints.
    val size = minOf(part.size, 2048)
    List(size) { index -> part[(index.toLong() * (part.size - 1) / (size - 1)).toInt()].pair() }
}

@Composable
internal fun PublicationPreview(
    path: PublicationPath,
    start: Int,
    end: Int,
    height: Int,
    showPrivate: Boolean,
) {
    val original =
        remember(path, showPrivate) {
            if (showPrivate) path.cropped(0, 0).previewLines() else emptyList()
        }
    val lines = remember(path, start, end) { path.cropped(start, end).previewLines() }
    val pins =
        if (lines.isEmpty()) emptyList()
        else
            listOf(
                MapPin(
                    "start",
                    lines.first().first(),
                    tr("起点", "Start"),
                    color = 0xff009688.toInt(),
                ),
                MapPin("finish", lines.last().last(), tr("终点", "End"), color = 0xff101010.toInt()),
            )
    TrailMap(
        Modifier.fillMaxWidth().height(height.dp).clip(RoundedCornerShape(22.dp)),
        lines = lines,
        reference = original,
        dashedReference = true,
        pins = pins,
        fitPadding = 64,
    )
}

@Composable
private fun PrivacyDistance(title: String, value: Int, maximum: Int, update: (Int) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f), fontSize = 16.sp)
        Text("$value m", color = Muted)
    }
    val maxSlider = minOf(maximum, maxOf(value, 1000))
    Slider(
        value.toFloat().coerceIn(0f, maxSlider.toFloat()),
        { update(it.roundToInt()) },
        Modifier.semantics { contentDescription = title },
        valueRange = 0f..maxSlider.toFloat(),
        colors = SliderDefaults.colors(activeTrackColor = Pine, thumbColor = Pine),
    )
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(tr("调整距离", "Adjust distance"), Modifier.weight(1f))
        Row(Modifier.background(Mist, RoundedCornerShape(10.dp))) {
            IconButton({ update(value - 1) }, enabled = value > 0) {
                Icon(Icons.Default.Remove, tr("减少一米", "Decrease one meter"))
            }
            VerticalDivider(Modifier.height(22.dp).align(Alignment.CenterVertically))
            IconButton({ update(value + 1) }, enabled = value < maximum) {
                Icon(Icons.Default.Add, tr("增加一米", "Increase one meter"))
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun PublicationPrivacy(
    path: PublicationPath,
    initialStart: Int,
    initialEnd: Int,
    close: () -> Unit,
    apply: (Int, Int) -> Unit,
) {
    var start by rememberSaveable { mutableIntStateOf(initialStart) }
    var end by rememberSaveable { mutableIntStateOf(initialEnd) }
    var linked by rememberSaveable { mutableStateOf(start == end) }
    val maximum = (path.length * (if (linked) .49 else .99)).toInt().coerceIn(1, 1_000_000)
    val length = path.length - start - end
    ModalBottomSheet(
        onDismissRequest = close,
        containerColor = Mist,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Box(
            Modifier.fillMaxWidth().padding(horizontal = 14.dp),
            contentAlignment = Alignment.Center,
        ) {
            TextButton(close, modifier = Modifier.align(Alignment.CenterStart)) {
                Text(tr("取消", "Cancel"))
            }
            Text(tr("隐藏起终点", "Hide endpoints"), fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
            IconButton(
                { apply(start, end) },
                enabled = length >= 1,
                modifier = Modifier.align(Alignment.CenterEnd),
            ) {
                Icon(Icons.Default.Check, tr("完成", "Done"))
            }
        }
        Column(
            Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Column(Modifier.background(Color.White, RoundedCornerShape(22.dp))) {
                PublicationPreview(path, start, end, 280, true)
                Row(Modifier.padding(16.dp)) {
                    Text(tr("预计公开", "Visible length"), Modifier.weight(1f))
                    Text("%.2f km".format(maxOf(0.0, length) / 1000), color = Muted)
                }
                HorizontalDivider(Modifier.padding(start = 16.dp))
                Text(
                    tr("虚线部分仅自己可见", "Dashed sections stay private"),
                    Modifier.padding(16.dp),
                    color = Muted,
                )
            }
            Column(
                Modifier.fillMaxWidth()
                    .background(Color.White, RoundedCornerShape(18.dp))
                    .padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                if (start + end > 0)
                    TextButton({
                        start = 0
                        end = 0
                    }) {
                        Text(tr("取消隐藏，显示完整线路", "Show full route"), color = Pine)
                    }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(tr("两端隐藏相同距离", "Hide equal distances"), Modifier.weight(1f))
                    Switch(
                        linked,
                        {
                            linked = it
                            if (it) end = start
                        },
                    )
                }
                HorizontalDivider()
                PrivacyDistance(
                    if (linked) tr("起点与终点各隐藏", "Hide at each end")
                    else tr("起点隐藏", "Hide from start"),
                    start,
                    maximum,
                ) {
                    start = it
                    if (linked) end = it
                }
                if (!linked) {
                    HorizontalDivider()
                    PrivacyDistance(tr("终点隐藏", "Hide from end"), end, maximum) { end = it }
                }
                if (length < 1)
                    Text(
                        tr("请缩短隐藏距离，至少保留一段线路。", "Keep at least one meter of the route."),
                        color = RedStop,
                    )
            }
            Text(
                tr(
                    "检查住宅和工作地点是否仍可辨认。最终公开内容以发布页上的预览为准。",
                    "Check that home and work remain private. See the publication preview before sharing.",
                ),
                color = Muted,
                fontSize = 13.sp,
            )
        }
    }
}
