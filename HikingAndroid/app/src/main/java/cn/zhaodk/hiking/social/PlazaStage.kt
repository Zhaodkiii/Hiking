package cn.zhaodk.hiking.social

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import cn.zhaodk.hiking.HikerModel
import cn.zhaodk.hiking.Look
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.tr
import cn.zhaodk.hiking.explore.Route
import cn.zhaodk.hiking.localLook
import cn.zhaodk.hiking.presets
import coil.compose.AsyncImage
import java.time.*
import java.time.format.DateTimeFormatter
import kotlin.math.*
import kotlinx.coroutines.*
import org.json.JSONObject

internal fun plazaVisitors(
    calendar: JSONObject?,
    route: String?,
    date: LocalDate?,
): List<JSONObject> {
    val people =
        calendar?.rows("people").orEmpty().filter {
            it.optBoolean("visible") || it.optBoolean("mine")
        }
    return (calendar?.rows("teams").orEmpty() + people)
        .filter {
            (route.isNullOrBlank() || route == it.str("route_id")) &&
                (date == null || it.str("day") == date.toString())
        }
        .sortedWith(
            compareBy({ it.str("day") }, { it.str("departure").ifBlank { "99" } }, { it.str("id") })
        )
}

private fun JSONObject.nameplate(): String =
    if (has("capacity")) tripName() + " · " + str("size") + "/" + str("capacity")
    else str("name") + if (optBoolean("mine")) " · 我" else " · 单人"

internal fun JSONObject.clock(compact: Boolean): String {
    val date = runCatching { LocalDate.parse(str("day")) }.getOrNull()
    val f = DateTimeFormatter.ofPattern(if (compact) "EEE" else "M月d日 EEE")
    return date?.format(f).orEmpty() + " " + str("departure").take(5).ifBlank { "待定" }
}

private fun JSONObject.callToAction() =
    when {
        optBoolean("member") -> "我的队伍"
        optBoolean("pending") -> "已申请 · 查看"
        has("capacity") &&
            (optInt("size") >= optInt("capacity") || str("visibility") == "invite") -> "查看计划"
        has("capacity") -> "申请加入"
        optBoolean("mine") -> "编辑出行"
        optBoolean("invites") -> "聊聊并邀同行"
        else -> "聊一聊"
    }

private val panel = Color.White.copy(alpha = .9f)
private val stageInk = Color(0xff152f25)
private val stageGreen = Color(0xff006741)

@Composable
private fun Shore(close: Boolean, wide: Boolean, pan: Float, vista: Int) {
    val asset =
        when {
            wide && vista in 0..2 -> "Vista$vista"
            close -> "PlazaPortrait"
            wide -> "PlazaPanorama"
            else -> "PlazaLake"
        }
    Box(Modifier.fillMaxSize().clip(RoundedCornerShape(0.dp)).background(Color(0xffd7ece7))) {
        val center = listOf(.55f, .73f, .236f, .52f)[vista]
        val bias = if (wide) (center - .5f) * 2.36f else 0f
        AsyncImage(
            "file:///android_asset/$asset.png",
            null,
            Modifier.fillMaxSize(),
            contentScale = ContentScale.Crop,
            alignment =
                androidx.compose.ui.BiasAlignment(
                    (if (close) bias else pan + bias).coerceIn(-1f, 1f),
                    0f,
                ),
        )
        if (wide && vista != 3) return@Box
        val lifecycle = LocalLifecycleOwner.current.lifecycle
        val clock = remember { mutableFloatStateOf(0f) }
        LaunchedEffect(lifecycle) {
            lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
                while (isActive) {
                    clock.floatValue =
                        (android.os.SystemClock.elapsedRealtime() % 1_000_000) / 1000f
                    delay(56)
                }
            }
        }
        Canvas(Modifier.fillMaxSize()) {
            val time = clock.floatValue
            repeat(48) { i ->
                val x = .5f + (if (close) .15f else .10f - pan * .2f) + sin(i * 799f) * .08f
                val y = (if (close) .457f else if (wide) .38f else .346f) + cos(i * 11f) * .047f
                val pulse = max(0f, sin(time * 2.8f + i * 431f)).pow(5)
                val r = (.85f + pulse * (if (close) 3.8f else 1.8f)) * density
                drawOval(
                    Color.White.copy(alpha = pulse * .8f),
                    Offset(x * size.width, y * size.height),
                    Size(r * 2.6f, r * 1.24f),
                )
            }
        }
    }
}

@Composable
private fun Actors(row: JSONObject?, boxWidth: Dp, limit: Dp, detail: Boolean) {
    val own = LocalContext.current.localLook()
    val count = row?.optInt("size", 1)?.coerceIn(1, 4) ?: 1
    val gap = if (detail) .58f else .8f
    val width = minOf(boxWidth / (gap * (count - 1) + 1f), limit * .65f)
    val height = width / .65f
    val plate = width * (gap * (count - 1) + 1f)
    var turn by remember(row) { mutableFloatStateOf(0f) }
    Box(Modifier.width(boxWidth).height(height), contentAlignment = Alignment.BottomCenter) {
        Canvas(Modifier.width(plate).height(height * .17f)) {
            drawOval(Color(0x5095d843))
            drawOval(Color(0xbfffec86), style = Stroke(3.dp.toPx()))
            drawOval(Color(0xfffaffd8), style = Stroke(1.dp.toPx()))
            drawOval(
                Color.Black.copy(alpha = .23f),
                Offset(size.width * .08f, size.height * .12f),
                Size(size.width * .84f, size.height * .55f),
            )
        }
        repeat(count) { index ->
            val profile =
                when {
                    row == null ||
                        row.optBoolean("mine") ||
                        row.optBoolean("member") && index == 0 -> own
                    row.has("capacity") ->
                        row.optJSONArray("member_looks")?.optJSONObject(index)?.let {
                            Look.read(it)
                        } ?: presets[index]
                    else -> row.optJSONObject("look")?.let { Look.read(it) } ?: presets[3]
                }
            val offset = (index - (count - 1) * .5f)
            HikerModel(
                profile,
                Modifier.offset(x = width * gap * offset, y = height * .018f * abs(offset))
                    .size(width, height),
                angle = if (detail) turn - 12f * offset else 0f,
                wave = count == 1 && !detail && row != null,
                drag = if (detail) ({ dx -> turn = (turn + dx) % 360f }) else null,
            )
        }
    }
}

@Composable
internal fun TimePill(date: LocalDate?, set: (LocalDate?) -> Unit, flat: Boolean = false) {
    var calendar by remember { mutableStateOf(false) }
    val today = LocalDate.now(tripZone)
    val context = LocalContext.current
    Box {
        Row(
            Modifier.background(if (flat) Color.Transparent else panel, CircleShape)
                .clickable { calendar = true }
                .padding(horizontal = if (flat) 12.dp else 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            val color = if (flat) pine else stageGreen
            Icon(Icons.Outlined.CalendarMonth, "日期", Modifier.size(16.dp), tint = color)
            Text(
                date?.format(DateTimeFormatter.ofPattern("M月d日")) ?: tr("未来 7 天", "Next 7 days"),
                color = color,
                fontSize = 14.sp,
                fontWeight = FontWeight.Bold,
            )
            Icon(Icons.Outlined.ExpandMore, null, Modifier.size(15.dp), tint = color)
        }
        DropdownMenu(calendar, { calendar = false }) {
            DropdownMenuItem(
                { Text("未来 7 天") },
                {
                    calendar = false
                    set(null)
                },
            )
            repeat(7) { i ->
                val d = today.plusDays(i.toLong())
                DropdownMenuItem(
                    { Text(d.format(DateTimeFormatter.ofPattern("M月d日 EEE"))) },
                    {
                        calendar = false
                        set(d)
                    },
                )
            }
            DropdownMenuItem(
                { Text("选择日期…") },
                {
                    calendar = false
                    val initial = date ?: today
                    android.app
                        .DatePickerDialog(
                            context,
                            { _, year, month, day -> set(LocalDate.of(year, month + 1, day)) },
                            initial.year,
                            initial.monthValue - 1,
                            initial.dayOfMonth,
                        )
                        .apply {
                            datePicker.minDate =
                                today
                                    .atStartOfDay(ZoneId.systemDefault())
                                    .toInstant()
                                    .toEpochMilli()
                            datePicker.maxDate =
                                today
                                    .plusDays(366)
                                    .atStartOfDay(ZoneId.systemDefault())
                                    .toInstant()
                                    .toEpochMilli()
                        }
                        .show()
                },
            )
        }
    }
}

@Composable
internal fun PlazaStage(
    modifier: Modifier,
    visits: List<JSONObject>,
    date: LocalDate?,
    setDate: (LocalDate?) -> Unit,
    full: Boolean = false,
    routeHeader: Boolean = false,
    busy: Boolean = false,
    back: () -> Unit,
    directory: (() -> Unit)? = null,
    initial: String? = null,
    openRoute: ((Route) -> Unit)? = null,
    choose: (JSONObject) -> Unit,
) {
    var selected by remember(visits) { mutableStateOf<JSONObject?>(null) }
    var jumped by remember(initial) { mutableStateOf(false) }
    LaunchedEffect(initial, visits) {
        if (!jumped && !initial.isNullOrBlank() && visits.isNotEmpty()) {
            selected = visits.firstOrNull { it.str("id") == initial }
            jumped = true
        }
    }
    val current = selected
    val list = rememberLazyListState()
    LaunchedEffect(date) { list.scrollToItem(0) }
    val context = LocalContext.current
    val prefs = remember { context.getSharedPreferences("plaza", 0) }
    var vista by remember { mutableIntStateOf(prefs.getInt("environment", 0).coerceIn(0, 3)) }
    var choosingVista by remember { mutableStateOf(false) }
    val routeKey = current?.str("route_id").orEmpty()
    var route by remember(routeKey) { mutableStateOf<Route?>(null) }
    LaunchedEffect(routeKey) {
        if (validId(routeKey))
            try {
                route =
                    Route(Api.get("hiking/route-versions/$routeKey/")).takeIf {
                        it.version == routeKey
                    }
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                route = null
            }
    }
    fun exitFocus() {
        if (selected != null && initial.isNullOrBlank()) selected = null else back()
    }
    if (full) BackHandler { exitFocus() }
    BoxWithConstraints(modifier.background(Color(0xffd9e8e0))) {
        val h = maxHeight
        val w = maxWidth
        val pan by
            remember(visits.size) {
                derivedStateOf {
                    if (visits.size <= 2) 0f
                    else
                        ((list.firstVisibleItemIndex +
                            list.firstVisibleItemScrollOffset /
                                (list.layoutInfo.visibleItemsInfo.firstOrNull()?.size ?: 1)
                                    .coerceAtLeast(1)
                                    .toFloat()) / (visits.size - 1) - .5f) * 1.5f
                }
            }
        Shore(current != null, full, pan, vista)
        if (current != null) {
            val cast = current.lineup(context.localLook()).take(4)
            val count = cast.size
            var member by remember(current) { mutableStateOf<Int?>(null) }
            val size = max(4.48f, (count * 1.01f + .30f) * h.value / w.value)
            val specialties = listOf("徒步", "摄影", "认路", "带队", "观鸟", "露营")
            val trail = route
            Column(
                Modifier.align(Alignment.TopCenter)
                    .padding(top = if (h < 520.dp) 14.dp else 25.dp)
                    .widthIn(min = minOf(205.dp, w * .62f), max = minOf(w * .79f, 340.dp))
                    .drawBehind {
                        val sw = this.size.width
                        val sh = this.size.height
                        drawRoundRect(
                            Color.White,
                            cornerRadius = androidx.compose.ui.geometry.CornerRadius(sh * .5f),
                        )
                        drawOval(
                            Color.White,
                            Offset(sw * .125f - 15.dp.toPx(), -sh * .05f),
                            Size(sw * .75f, sh * 1.1f),
                        )
                        drawOval(
                            Color.White,
                            Offset(sw * .225f + 30.dp.toPx(), -sh * .07f),
                            Size(sw * .55f, sh * 1.14f),
                        )
                        drawCircle(Color.White, 7.dp.toPx(), Offset(sw * .5f, sh + 15.dp.toPx()))
                    }
                    .clickable(enabled = trail != null && openRoute != null) {
                        if (trail != null) openRoute?.invoke(trail)
                    }
                    .padding(horizontal = 20.dp, vertical = 11.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                if (trail != null && h > 550.dp) MiniatureTrail(trail)
                Text(
                    current.nameplate(),
                    fontSize = 20.sp,
                    lineHeight = 24.sp,
                    color = stageInk,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (!current.has("capacity")) {
                    Text(
                        cast.firstOrNull()?.let { specialties[it.skill] } ?: "徒步",
                        fontWeight = FontWeight.Bold,
                        color = stageGreen,
                        fontSize = 16.sp,
                        lineHeight = 20.sp,
                    )
                    if (current.str("note").isNotBlank())
                        Text(
                            current.str("note"),
                            color = stageInk,
                            fontSize = 13.sp,
                            lineHeight = 16.sp,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                }
                Text(
                    current.clock(false),
                    fontSize = 15.sp,
                    lineHeight = 19.sp,
                    color = stageInk,
                    fontWeight = FontWeight.SemiBold,
                )
                if (current.str("area").isNotBlank())
                    Text(
                        current.str("area"),
                        fontSize = 13.sp,
                        lineHeight = 16.sp,
                        color = stageInk,
                        maxLines = 1,
                    )
                Text(
                    trail?.let { "${it.title} · ${it.kilometers} ›" }
                        ?: current.str("route_title").ifBlank {
                            current.str("route").ifBlank { "未指定线路" }
                        },
                    color = stageInk,
                    fontSize = 13.sp,
                    lineHeight = 16.sp,
                    maxLines = 1,
                    fontWeight = if (trail != null) FontWeight.Bold else FontWeight.Normal,
                )
            }
            val actorHeight = minOf(h * .368f, w * .96f / ((.58f * (count - 1) + 1f) * .65f))
            Box(Modifier.align(Alignment.BottomCenter).padding(bottom = h * .184f)) {
                Actors(current, w * .96f, actorHeight, true)
            }
            if (current.has("capacity")) {
                cast.forEachIndexed { i, person ->
                    val label =
                        when {
                            i == 0 && current.optBoolean("member") -> "我"
                            person != null -> specialties[person.skill]
                            i == 0 -> "组队"
                            else -> "同行"
                        }
                    Text(
                        label,
                        Modifier.align(Alignment.TopCenter)
                            .offset(
                                x = h * .928f / size * (i - (count - 1) * .5f),
                                y = h * .816f - actorHeight - 30.dp,
                            )
                            .clip(CircleShape)
                            .background(panel)
                            .clickable { member = if (member == i) null else i }
                            .padding(horizontal = 8.dp, vertical = 5.dp),
                        fontSize = 12.sp,
                        lineHeight = 15.sp,
                        fontWeight = FontWeight.Bold,
                        color = stageInk,
                    )
                }
                member?.let { i ->
                    val label =
                        cast.getOrNull(i)?.let { specialties[it.skill] } ?: "示意形象 · 成员信息以队伍详情为准"
                    Text(
                        if (i == 0 && current.optBoolean("member")) "我 · $label" else label,
                        Modifier.align(Alignment.BottomCenter)
                            .padding(bottom = 102.dp)
                            .background(panel, CircleShape)
                            .padding(9.dp),
                        color = stageInk,
                        fontWeight = FontWeight.Bold,
                        fontSize = 12.sp,
                    )
                }
            }
            Button(
                { choose(current) },
                Modifier.align(Alignment.BottomCenter)
                    .padding(bottom = if (h > 520.dp) 42.dp else 8.dp)
                    .heightIn(min = 50.dp)
                    .border(2.dp, panel, CircleShape),
                contentPadding = PaddingValues(horizontal = 32.dp, vertical = 8.dp),
                colors =
                    ButtonDefaults.buttonColors(
                        containerColor = stageGreen,
                        contentColor = Color.White,
                    ),
            ) {
                Text(current.callToAction(), fontSize = 17.sp, fontWeight = FontWeight.Bold)
            }
        } else if (visits.isEmpty()) {
            Column(
                Modifier.align(Alignment.BottomCenter)
                    .padding(bottom = h * (if (routeHeader) .18f else if (full) .30f else .1f)),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(
                    if (busy) "正在加载…" else "还没有约伴",
                    Modifier.background(panel, CircleShape)
                        .padding(horizontal = 15.dp, vertical = 7.dp),
                    color = stageInk,
                    fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                )
                Actors(null, w * .5f, h * (if (full) .23f else .47f), false)
            }
        } else {
            LazyRow(
                Modifier.align(Alignment.BottomCenter)
                    .fillMaxWidth()
                    .padding(bottom = h * (if (routeHeader) .14f else if (full) .26f else .09f)),
                state = list,
                horizontalArrangement = Arrangement.SpaceEvenly,
                verticalAlignment = Alignment.Bottom,
                contentPadding = PaddingValues(horizontal = 9.dp),
            ) {
                itemsIndexed(visits, key = { _, row -> row.str("id") }) { i, row ->
                    val fraction = if (row.has("capacity")) .54f else .385f
                    val actorWidth = if (visits.size == 1) w * .85f else w * fraction
                    val maxActorHeight =
                        when {
                            full -> h * .236f
                            routeHeader -> h * .387f
                            else -> h * .43f
                        }
                    Column(
                        Modifier.width(actorWidth)
                            .padding(bottom = if (i % 2 == 0) h * .027f else 0.dp)
                            .clickable { if (full) selected = row else choose(row) },
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Column(
                            Modifier.clip(RoundedCornerShape(15.dp))
                                .background(panel)
                                .padding(horizontal = 10.dp, vertical = 6.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                        ) {
                            Text(
                                row.nameplate(),
                                fontSize = 14.sp,
                                fontWeight = FontWeight.Bold,
                                color = stageInk,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                row.clock(routeHeader),
                                fontSize = 11.sp,
                                color = stageInk,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        Actors(row, actorWidth, maxActorHeight, false)
                    }
                }
            }
        }
        Row(
            Modifier.align(if (routeHeader) Alignment.BottomCenter else Alignment.TopCenter)
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = if (routeHeader) 22.dp else 12.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (full)
                IconButton({ exitFocus() }, Modifier.size(42.dp).background(panel, CircleShape)) {
                    Icon(Icons.Outlined.ChevronLeft, "返回", tint = stageInk)
                }
            if (selected == null) {
                TimePill(date, setDate)
                Box {
                    IconButton(
                        { if (full) choosingVista = true else back() },
                        Modifier.size(44.dp).background(panel, CircleShape),
                    ) {
                        Icon(
                            if (full) Icons.Outlined.Panorama else Icons.Outlined.OpenInFull,
                            if (full) "切换场景" else "展开",
                            tint = stageInk,
                        )
                    }
                    DropdownMenu(choosingVista, { choosingVista = false }) {
                        listOf("雪山草甸", "杉林溪谷", "海岸栈道", "湖畔原景").forEachIndexed { i, title ->
                            DropdownMenuItem(
                                { Text(title) },
                                {
                                    vista = i
                                    prefs.edit().putInt("environment", i).apply()
                                    choosingVista = false
                                },
                                leadingIcon = { if (vista == i) Icon(Icons.Outlined.Check, null) },
                            )
                        }
                    }
                }
            }
        }
        if (full && current == null)
            TextButton(
                { directory?.invoke() },
                Modifier.align(Alignment.BottomCenter)
                    .padding(bottom = 36.dp)
                    .background(panel, CircleShape),
            ) {
                Text(
                    if (visits.isEmpty()) "登记出行或发起队伍" else "左右滑动浏览 · 约伴名单",
                    color = stageGreen,
                    fontWeight = FontWeight.SemiBold,
                )
            }
    }
}

@Composable
private fun MiniatureTrail(route: Route) {
    val lines = route.preview
    val points = remember(lines) { lines.flatten() }
    if (points.isEmpty()) return
    val north = points.maxOf { it.first }
    val west = points.minOf { it.second }
    val dx = (points.maxOf { it.second } - west).coerceAtLeast(.00001)
    val dy = (north - points.minOf { it.first }).coerceAtLeast(.00001)
    Canvas(Modifier.size(186.dp, 85.dp)) {
        val w = size.width
        val h = size.height
        drawOval(Color(0xff789537), Offset(0f, h * .15f), Size(w, h * .84f))
        drawOval(Color(0xffb5dd6d), Offset(0f, h * .08f), Size(w, h * .84f))
        val path = Path()
        lines.forEach { line ->
            line.forEachIndexed { i, p ->
                val x = w * (.15f + .7f * ((p.second - west) / dx).toFloat())
                val y = h * (.22f + .55f * ((north - p.first) / dy).toFloat())
                if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
            }
        }
        drawPath(
            path,
            Color.White,
            style = Stroke(6.dp.toPx(), cap = androidx.compose.ui.graphics.StrokeCap.Round),
        )
        drawPath(
            path,
            stageGreen,
            style = Stroke(3.dp.toPx(), cap = androidx.compose.ui.graphics.StrokeCap.Round),
        )
        repeat(12) { i ->
            val a = i * PI / 6
            val base =
                Offset(w * (.5f + .44f * cos(a).toFloat()), h * (.5f + .38f * sin(a).toFloat()))
            drawLine(Color(0xff926d40), base, base - Offset(0f, 7.dp.toPx()), 2.dp.toPx())
            drawCircle(Color(0xff299b42), (3 + i % 4).dp.toPx(), base - Offset(0f, 8.dp.toPx()))
        }
    }
}
