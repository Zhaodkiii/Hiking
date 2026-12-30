package cn.zhaodk.hiking.social

import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.snapping.rememberSnapFlingBehavior
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.zhaodk.hiking.HikerModel
import cn.zhaodk.hiking.Look
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.localLook
import coil.compose.AsyncImage
import java.time.*
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.*
import org.json.JSONObject

internal fun JSONObject.lineup(local: Look): List<Look?> {
    val portraits = optJSONArray("member_looks")
    val team = has("capacity")
    val count = if (team) (portraits?.length() ?: optInt("size")).coerceIn(1, 100) else 1
    return List(count) { i ->
        when {
            i == 0 && (optBoolean("mine") || optBoolean("member")) -> local
            team -> portraits?.optJSONObject(i)?.let(Look::read)
            else -> optJSONObject("look")?.let(Look::read)
        }
    }
}

internal fun JSONObject.displayName() = if (has("capacity")) tripName() else str("name")

private fun JSONObject.occupancy() =
    if (has("capacity")) "${optInt("size")}/${optInt("capacity")}"
    else if (optBoolean("mine")) "我" else ""

@Composable
private fun TrailFigures(row: JSONObject, height: Dp) {
    val own = LocalContext.current.localLook()
    val cast = remember(row, own) { row.lineup(own).take(3) }
    val h = if (cast.size == 3) height * .88f else height
    Box(
        Modifier.height(height).width(h * (.54f + .47f * (cast.size - 1))),
        contentAlignment = Alignment.BottomCenter,
    ) {
        cast.forEachIndexed { index, look ->
            val center = index - (cast.size - 1) * .5f
            Box(
                Modifier.offset(x = h * .47f * center).requiredWidth(h * .70f).height(h),
                contentAlignment = Alignment.Center,
            ) {
                Canvas(Modifier.fillMaxSize()) {
                    drawOval(
                        Color.Black.copy(alpha = .09f),
                        Offset(size.width * .22f, size.height * .905f),
                        androidx.compose.ui.geometry.Size(size.width * .56f, size.height * .06f),
                    )
                }
                if (look == null)
                    Icon(
                        Icons.Outlined.Hiking,
                        "未公开",
                        Modifier.size(h * .54f),
                        tint = secondary.copy(alpha = .48f),
                    )
                else HikerModel(look, Modifier.fillMaxSize(), angle = 0f, wave = cast.size == 1)
            }
        }
    }
}

@Composable
private fun TrailSegment(first: Boolean, last: Boolean) {
    val green = Color(0xff32c759)
    val ring = pine
    val white = MaterialTheme.colorScheme.background
    Box(Modifier.fillMaxWidth().height(20.dp), contentAlignment = Alignment.Center) {
        Canvas(Modifier.fillMaxSize()) {
            val w = size.width
            val y = size.height / 2f
            val dash = 4.dp.toPx()
            val track =
                Path().apply {
                    moveTo(if (first) 9.dp.toPx() else 0f, y)
                    quadraticTo(w * .25f, y + 5.dp.toPx(), w * .5f, y)
                    if (!last) quadraticTo(w * .75f, y - 5.dp.toPx(), w, y)
                }
            drawPath(
                track,
                green.copy(alpha = .55f),
                style =
                    Stroke(
                        1.3.dp.toPx(),
                        cap = StrokeCap.Round,
                        pathEffect = PathEffect.dashPathEffect(floatArrayOf(dash, dash)),
                    ),
            )
            drawCircle(ring, radius = 5.dp.toPx())
            drawCircle(white, radius = 3.2.dp.toPx())
        }
        if (first)
            Icon(
                Icons.Outlined.Flag,
                null,
                Modifier.align(Alignment.CenterStart).offset(5.dp, (-5).dp).size(14.dp),
                tint = green,
            )
    }
}

@Composable
internal fun PlazaTimeline(
    visits: List<JSONObject>,
    date: LocalDate?,
    select: (LocalDate?) -> Unit,
    busy: Boolean,
    error: String?,
    retry: () -> Unit,
    directory: () -> Unit,
    create: () -> Unit,
    choose: (JSONObject) -> Unit,
) {
    val guest = Api.guest || Api.userId == null
    val teams = visits.count { it.has("capacity") }
    Column(
        Modifier.fillMaxWidth().padding(horizontal = 6.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Row(
            Modifier.fillMaxWidth().heightIn(min = 44.dp).padding(end = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            TimePill(date, select, flat = true)
            Spacer(Modifier.weight(1f))
            if (visits.isNotEmpty()) {
                Row(
                    Modifier.heightIn(min = 44.dp).clickable(onClick = directory),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    val label =
                        if (guest && teams == visits.size) "$teams 支队伍"
                        else "$teams 支队伍 · ${visits.size-teams} 人"
                    Text(label, color = secondary, fontSize = 15.sp)
                    Icon(
                        Icons.Outlined.ChevronRight,
                        "全部同行",
                        Modifier.size(18.dp),
                        tint = secondary,
                    )
                }
            }
        }
        when {
            busy && visits.isEmpty() ->
                Box(Modifier.fillMaxWidth().height(90.dp), contentAlignment = Alignment.Center) {
                    CircularProgressIndicator(Modifier.size(24.dp))
                }
            error != null ->
                TextButton(
                    retry,
                    Modifier.align(Alignment.CenterHorizontally).heightIn(min = 70.dp),
                ) {
                    Text("$error · 重试")
                }
            visits.isEmpty() -> {
                val gray = if (isSystemInDarkTheme()) Color(0xff242529) else Color(0xfff2f2f7)
                Box(
                    Modifier.fillMaxWidth().heightIn(min = 114.dp).clip(RoundedCornerShape(20.dp))
                ) {
                    AsyncImage(
                        cn.zhaodk.hiking.R.drawable.meadow,
                        null,
                        Modifier.matchParentSize(),
                        contentScale = ContentScale.Crop,
                        alignment = Alignment.BottomCenter,
                    )
                    Box(
                        Modifier.matchParentSize()
                            .background(
                                Brush.horizontalGradient(
                                    0f to gray,
                                    .38f to gray.copy(alpha = .94f),
                                    .83f to Color.Transparent,
                                )
                            )
                    )
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(
                            Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Text(
                                if (guest) "暂无公开队伍" else "还没有公开约伴",
                                fontSize = 17.sp,
                                fontWeight = FontWeight.SemiBold,
                            )
                            Button(
                                create,
                                colors = ButtonDefaults.buttonColors(containerColor = pine),
                            ) {
                                Text(if (guest) "登录查看同行" else "＋ 发起约伴")
                            }
                        }
                        HikerModel(
                            LocalContext.current.localLook(),
                            Modifier.size(86.dp, 98.dp),
                            0f,
                        )
                    }
                }
            }
            else ->
                key(visits.first().str("id")) {
                    BoxWithConstraints(Modifier.fillMaxWidth()) {
                        val min = if (LocalDensity.current.fontScale > 1.3f) 165.dp else 112.dp
                        val width = (maxWidth / 3.15f).coerceIn(min, 192.dp)
                        val list = rememberLazyListState()
                        LazyRow(state = list, flingBehavior = rememberSnapFlingBehavior(list)) {
                            itemsIndexed(visits, key = { _, v -> v.str("id") }) { i, v ->
                                Column(
                                    Modifier.width(width).clickable { choose(v) },
                                    horizontalAlignment = Alignment.CenterHorizontally,
                                    verticalArrangement = Arrangement.spacedBy(3.dp),
                                ) {
                                    TrailFigures(v, 76.dp)
                                    TrailSegment(i == 0, i == visits.lastIndex)
                                    Row(
                                        Modifier.padding(horizontal = 5.dp),
                                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                                    ) {
                                        Text(
                                            v.displayName(),
                                            Modifier.weight(1f, false),
                                            fontSize = 14.sp,
                                            lineHeight = 18.sp,
                                            maxLines = 1,
                                            overflow = TextOverflow.Ellipsis,
                                            fontWeight = FontWeight.SemiBold,
                                        )
                                        if (v.occupancy().isNotBlank())
                                            Text(
                                                v.occupancy(),
                                                color = pine,
                                                fontSize = 14.sp,
                                                lineHeight = 18.sp,
                                            )
                                    }
                                    Text(
                                        v.clock(true),
                                        color = secondary,
                                        fontSize = 13.sp,
                                        lineHeight = 16.sp,
                                        maxLines = 1,
                                    )
                                }
                            }
                        }
                    }
                }
        }
    }
}

@Composable
internal fun TimelineDirectory(
    visits: List<JSONObject>,
    back: () -> Unit,
    choose: (JSONObject) -> Unit,
) {
    var filter by remember { mutableIntStateOf(0) }
    val days =
        remember(filter, visits) {
            visits
                .filter { filter == 0 || it.has("capacity") == (filter == 1) }
                .groupBy { it.str("day") }
        }
    Column(Modifier.fillMaxSize()) {
        Bar("全部同行", back)
        Row(
            Modifier.padding(horizontal = 19.dp, vertical = 8.dp)
                .background(secondary.copy(alpha = .12f), RoundedCornerShape(10.dp))
                .padding(2.dp)
        ) {
            listOf("全部", "队伍", "单人").forEachIndexed { i, title ->
                Box(
                    Modifier.weight(1f)
                        .clip(RoundedCornerShape(8.dp))
                        .background(
                            if (filter == i) MaterialTheme.colorScheme.surface
                            else Color.Transparent
                        )
                        .clickable { filter = i }
                        .heightIn(min = 32.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        title,
                        fontSize = 14.sp,
                        fontWeight = if (filter == i) FontWeight.Bold else FontWeight.Normal,
                    )
                }
            }
        }
        if (days.isEmpty())
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text("暂无相关出行", fontSize = 20.sp, fontWeight = FontWeight.Bold)
            }
        LazyColumn(Modifier.padding(horizontal = 19.dp)) {
            days.forEach { (day, rows) ->
                item {
                    Text(
                        runCatching {
                                LocalDate.parse(day)
                                    .format(DateTimeFormatter.ofPattern("M月d日 EEEE"))
                            }
                            .getOrDefault(day),
                        Modifier.padding(top = 25.dp, bottom = 4.dp),
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 17.sp,
                    )
                }
                items(rows, key = { it.str("id") }) { visitor ->
                    Row(
                        Modifier.fillMaxWidth()
                            .clickable { choose(visitor) }
                            .padding(vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Box(Modifier.width(76.dp), contentAlignment = Alignment.Center) {
                            TrailFigures(visitor, 57.dp)
                        }
                        Column(
                            Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(6.dp),
                        ) {
                            Text(
                                visitor.displayName(),
                                fontSize = 17.sp,
                                fontWeight = FontWeight.SemiBold,
                                maxLines = 2,
                            )
                            Text(
                                listOf(
                                        visitor.str("departure").take(5).ifBlank { "待定" },
                                        visitor.str("route_title"),
                                        visitor.str("route"),
                                    )
                                    .filter { it.isNotEmpty() }
                                    .joinToString(" · "),
                                fontSize = 15.sp,
                                color = secondary,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        Text(visitor.occupancy().ifBlank { "单人" }, color = pine, fontSize = 15.sp)
                        Icon(
                            Icons.Outlined.ChevronRight,
                            null,
                            Modifier.size(16.dp),
                            tint = secondary,
                        )
                    }
                    HorizontalDivider(Modifier.padding(start = 88.dp))
                }
            }
        }
    }
}
