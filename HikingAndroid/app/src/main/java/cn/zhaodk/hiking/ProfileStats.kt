package cn.zhaodk.hiking

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Verified
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.*
import androidx.compose.ui.geometry.*
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.work.WorkInfo
import androidx.work.WorkManager
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.explore.RouteLineSample
import cn.zhaodk.hiking.recording.*
import coil.compose.AsyncImage
import java.io.File
import java.text.DecimalFormat
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.*
import org.json.JSONArray

@Composable
private fun secondaryLabel() = if (isSystemInDarkTheme()) Color(0xffaeaeb2) else Color(0xff8e8e93)

@Composable
internal fun ProfileYear(
    count: Int,
    km: Double,
    ascent: Double,
    hours: Double,
    months: List<Double>,
    local: Boolean,
    format: DecimalFormat,
    expanded: Boolean,
    toggle: () -> Unit,
) {
    val pine = MaterialTheme.colorScheme.primary
    val gray = secondaryLabel()
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(16.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                "今年的徒步",
                fontSize = 17.sp,
                lineHeight = 21.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = 0.sp,
            )
            if (local) Text("  本机记录", color = gray, fontSize = 12.sp, lineHeight = 16.sp)
            Spacer(Modifier.weight(1f))
            Row(
                Modifier.clip(CircleShape)
                    .clickable(role = Role.Button, onClick = toggle)
                    .semantics { stateDescription = if (expanded) "已展开" else "已收起" }
                    .padding(horizontal = 2.dp),
                horizontalArrangement = Arrangement.spacedBy(9.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (expanded)
                    Icon(Icons.Outlined.KeyboardArrowUp, null, Modifier.size(18.dp), tint = pine)
                else
                    Canvas(Modifier.size(18.dp, 14.dp)) {
                        val w = size.width / 3
                        repeat(3) { i ->
                            val h = (7 + 2 * i).dp.toPx()
                            drawRoundRect(
                                pine,
                                Offset(w * i + 1.dp.toPx(), size.height - h - 1.dp.toPx()),
                                Size(w - 2.dp.toPx(), h),
                                CornerRadius(1.dp.toPx()),
                                style = Stroke(1.15.dp.toPx()),
                            )
                        }
                    }
                Text(
                    "月度趋势",
                    fontSize = 13.sp,
                    lineHeight = 18.sp,
                    color = pine,
                    fontWeight = FontWeight.Medium,
                    letterSpacing = 0.sp,
                )
            }
        }
        BoxWithConstraints(Modifier.fillMaxWidth()) {
            val text = format.format(km)
            val numberWidth = maxWidth.value - 104
            val factor =
                (numberWidth / (text.length * 31f + 37f) / LocalDensity.current.fontScale).coerceIn(
                    .55f,
                    1f,
                )
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(16.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(
                        text,
                        Modifier.alignByBaseline(),
                        fontSize = (49 * factor).sp,
                        lineHeight = (57 * factor).sp,
                        color = pine,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = (-1).sp,
                        maxLines = 1,
                    )
                    Text(
                        "km",
                        Modifier.alignByBaseline(),
                        fontSize = (22 * factor).sp,
                        lineHeight = (26 * factor).sp,
                        color = pine,
                        fontWeight = FontWeight.Bold,
                        letterSpacing = (-.6).sp,
                    )
                }
                YearCurve(months, pine, Modifier.weight(1f).height(52.dp))
            }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            val ascentText = remember(ascent) { DecimalFormat("#,##0").format(ascent) }
            listOf("$count" to "次数", "$ascentText m" to "累计爬升", "${format.format(hours)} h" to "时长")
                .forEach { (value, label) ->
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        Text(
                            value,
                            fontWeight = FontWeight.Bold,
                            fontSize = 20.sp,
                            lineHeight = 24.sp,
                            letterSpacing = 0.sp,
                        )
                        Text(
                            label,
                            color = gray,
                            fontSize = 12.sp,
                            lineHeight = 15.sp,
                            letterSpacing = 0.sp,
                        )
                    }
                }
        }
    }
    AnimatedVisibility(expanded) {
        if (count == 0) Text("今年暂无徒步数据", fontSize = 13.sp, color = gray)
        else {
            val sparse = months.count { it > 0 } < 2
            val peak = months.maxOrNull()?.coerceAtLeast(1.0) ?: 1.0
            Row(
                Modifier.fillMaxWidth().heightIn(min = if (sparse) 26.dp else 68.dp),
                horizontalArrangement = Arrangement.spacedBy(5.dp),
                verticalAlignment = Alignment.Bottom,
            ) {
                months.forEachIndexed { index, meters ->
                    val label = "${index+1} 月，${format.format(meters/1000)} 公里"
                    Column(
                        Modifier.weight(1f).clearAndSetSemantics { contentDescription = label },
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Box(
                            Modifier.fillMaxWidth()
                                .height(
                                    if (sparse) 6.dp else (48 * meters / peak).coerceAtLeast(0.0).dp
                                )
                                .background(
                                    when {
                                        !sparse -> pine.copy(alpha = .65f)
                                        meters > 0 -> pine
                                        else -> gray.copy(alpha = .17f)
                                    },
                                    RoundedCornerShape(4.dp),
                                )
                        )
                        Text(
                            "${index+1}",
                            fontSize = 11.sp,
                            lineHeight = 14.sp,
                            color = if (sparse && meters > 0) pine else gray,
                        )
                    }
                }
            }
        }
    }
}

// Monotone cubic interpolation. Zero derivatives at extrema keep the curve inside each month
// interval.
@Composable
private fun YearCurve(months: List<Double>, pine: Color, modifier: Modifier) {
    Canvas(modifier) {
        val peak = months.maxOrNull() ?: 0.0
        if (peak <= 0.0 || months.size < 2) {
            drawLine(
                pine,
                Offset(0f, center.y),
                Offset(size.width, center.y),
                2.dp.toPx(),
                StrokeCap.Round,
            )
            return@Canvas
        }
        val ys =
            months.map { 2.dp.toPx() + (size.height - 4.dp.toPx()) * (1 - it / peak).toFloat() }
        val dx = size.width / ys.lastIndex
        val dy = ys.zipWithNext { a, b -> b - a }
        fun derivative(i: Int): Float {
            if (i == 0) return dy.first()
            if (i == ys.lastIndex) return dy.last()
            val a = dy[i - 1]
            val b = dy[i]
            return if (a * b <= 0f) 0f else 2f * a * b / (a + b)
        }
        val line =
            Path().apply {
                moveTo(0f, ys.first())
                for (i in 1..ys.lastIndex) {
                    val x = i * dx
                    cubicTo(
                        x - 2 * dx / 3,
                        ys[i - 1] + derivative(i - 1) / 3,
                        x - dx / 3,
                        ys[i] - derivative(i) / 3,
                        x,
                        ys[i],
                    )
                }
            }
        drawPath(line, pine, style = Stroke(2.dp.toPx(), cap = StrokeCap.Round))
        line.lineTo(size.width, size.height)
        line.lineTo(0f, size.height)
        line.close()
        drawPath(line, Brush.verticalGradient(listOf(pine.copy(.21f), pine.copy(0f))))
    }
}

private data class Patch(
    val slot: Int,
    val title: String,
    val threshold: Double,
    val progress: Float,
) {
    val earned
        get() = progress >= 1f
}

private fun medalRules(medals: JSONArray?, values: List<Double>): List<Patch> {
    val titles = listOf("初上山野", "百里足迹", "云端行者")
    val thresholds = listOf(1.0, 100.0, 10000.0)
    return (0 until (medals?.length() ?: 3))
        .mapNotNull { i ->
            val item = medals?.optJSONObject(i)
            if (medals != null && (item == null || !item.optBoolean("enabled", true)))
                return@mapNotNull null
            val slot = item?.optInt("slot", i) ?: i
            if (slot !in 0..2) return@mapNotNull null
            val goal = item?.optDouble("threshold", thresholds[slot]) ?: thresholds[slot]
            if (!goal.isFinite() || goal <= 0.0) return@mapNotNull null
            val title = item?.optString("title")?.takeIf { it.isNotBlank() } ?: titles[slot]
            Patch(slot, title, goal, (values[slot] / goal).coerceIn(0.0, 1.0).toFloat())
        }
        .distinctBy { it.slot }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ProfileAwards(
    medals: JSONArray?,
    values: List<Double>,
    open: Boolean,
    show: (Boolean) -> Unit,
) {
    val rules = remember(medals, values) { medalRules(medals, values) }
    if (rules.isEmpty()) return
    val pine = MaterialTheme.colorScheme.primary
    @Composable
    fun heading(expanded: Boolean) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                "我的勋章",
                Modifier.weight(1f),
                fontSize = 17.sp,
                lineHeight = 21.sp,
                fontWeight = FontWeight.Bold,
                letterSpacing = 0.sp,
            )
            Text(
                "${rules.count{it.earned}} / ${rules.size}",
                color = pine,
                fontSize = 15.sp,
                lineHeight = 20.sp,
            )
            if (!expanded)
                Icon(Icons.Outlined.ChevronRight, null, Modifier.padding(start = 6.dp).size(16.dp))
        }
    }
    Column(
        Modifier.fillMaxWidth().clickable(role = Role.Button, onClickLabel = "查看勋章进度") {
            show(true)
        },
        verticalArrangement = Arrangement.spacedBy(18.dp),
    ) {
        heading(false)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            rules.forEach { patch ->
                Column(
                    Modifier.weight(1f).semantics(mergeDescendants = true) {
                        stateDescription = if (patch.earned) "已获得" else "未获得"
                    },
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    PatchImage(patch, 76.dp, false)
                    Text(patch.title, fontSize = 13.sp, lineHeight = 17.sp, letterSpacing = 0.sp)
                }
            }
        }
    }
    if (open)
        ModalBottomSheet(
            onDismissRequest = { show(false) },
            containerColor = Color.Transparent,
            shape = RectangleShape,
            dragHandle = null,
            scrimColor = Color.Black.copy(.20f),
        ) {
            val shape = RoundedCornerShape(40.dp)
            Column(
                Modifier.fillMaxWidth()
                    .padding(start = 8.dp, end = 8.dp, bottom = 8.dp)
                    .clip(shape)
                    .background(MaterialTheme.colorScheme.surface.copy(.94f))
                    .border(.5.dp, secondaryLabel().copy(.46f), shape)
                    .heightIn(min = 360.dp)
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 24.dp, vertical = 6.dp),
                verticalArrangement = Arrangement.spacedBy(18.dp),
            ) {
                Spacer(
                    Modifier.align(Alignment.CenterHorizontally)
                        .size(57.dp, 4.dp)
                        .background(secondaryLabel().copy(.58f), CircleShape)
                )
                heading(true)
                rules.forEach { patch ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(14.dp),
                    ) {
                        PatchImage(patch, 58.dp, true)
                        Column(
                            Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(7.dp),
                        ) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    patch.title,
                                    Modifier.weight(1f),
                                    fontSize = 17.sp,
                                    lineHeight = 21.sp,
                                    fontWeight = FontWeight.SemiBold,
                                )
                                if (patch.earned)
                                    Icon(
                                        Icons.Filled.Verified,
                                        "已获得",
                                        Modifier.size(19.dp),
                                        tint = pine,
                                    )
                            }
                            val name = listOf("完成徒步", "累计公里", "爬升米数")[patch.slot]
                            Text(
                                "$name · ${patch.threshold.toInt()}",
                                fontSize = 13.sp,
                                lineHeight = 17.sp,
                                color = secondaryLabel(),
                            )
                            LinearProgressIndicator(
                                progress = { patch.progress },
                                modifier = Modifier.fillMaxWidth().height(4.dp),
                                color = pine,
                                trackColor = secondaryLabel().copy(.20f),
                                drawStopIndicator = {},
                            )
                        }
                    }
                }
            }
        }
}

@Composable
private fun PatchImage(patch: Patch, size: Dp, expanded: Boolean) {
    val locked = !expanded && !patch.earned
    val desaturate = remember {
        ColorFilter.colorMatrix(ColorMatrix().apply { setToSaturation(.55f) })
    }
    Box(Modifier.size(size).clipToBounds()) {
        Image(
            painterResource(R.drawable.badges),
            null,
            Modifier.offset(x = -size * patch.slot)
                .wrapContentSize(Alignment.TopStart, unbounded = true)
                .size(size * 3, size),
            contentScale = ContentScale.FillBounds,
            alpha = if (locked) .74f else 1f,
            colorFilter = if (locked) desaturate else null,
        )
        if (locked)
            Icon(
                Icons.Filled.Lock,
                null,
                Modifier.align(Alignment.BottomEnd)
                    .size(19.dp)
                    .background(
                        if (isSystemInDarkTheme()) Color(0xff343435) else Color(0xffeeeeef),
                        CircleShape,
                    )
                    .padding(3.5.dp),
            )
    }
}

@Composable
internal fun ProfileHikePage(
    id: String,
    close: () -> Unit,
    onRecord: (List<Pair<Double, Double>>) -> Unit,
) {
    val context = LocalContext.current
    val owner = Api.userId.orEmpty()
    val saving = id.startsWith("generate:")
    val store = remember(context) { Store.get(context) }
    var selected by remember(id, owner) { mutableStateOf<Hike?>(null) }
    var failed by remember(id, owner) { mutableStateOf(false) }
    LaunchedEffect(owner, id) {
        try {
            selected =
                withContext(Dispatchers.IO) { store.load(id.removePrefix("generate:"), owner) }
            failed = selected == null
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        }
    }
    BackHandler(onBack = close)
    selected?.let { ActivityDetails(it, close, onRecord, autoSaveRoute = saving) }
        ?: Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            if (failed) TextButton(close) { Text("这条活动已不可用，返回") } else CircularProgressIndicator()
        }
}

@Composable
internal fun ProfileRecent(
    recent: List<Hike>,
    revision: Long,
    store: Store,
    formal: Boolean,
    push: (String) -> Unit,
) {
    val pine = MaterialTheme.colorScheme.primary
    val rows =
        remember(recent) {
            recent.filterNot { it.imported }.sortedByDescending { it.start }.take(3)
        }
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(
                "最近徒步",
                Modifier.weight(1f),
                fontWeight = FontWeight.Bold,
                fontSize = 17.sp,
                lineHeight = 21.sp,
                letterSpacing = 0.sp,
            )
            Row(
                Modifier.heightIn(min = 44.dp).clickable(role = Role.Button) { push("history") },
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Text("全部记录", fontSize = 15.sp, lineHeight = 20.sp, color = pine)
                Icon(Icons.Outlined.ChevronRight, null, Modifier.size(17.dp), tint = pine)
            }
        }
        if (rows.isEmpty()) {
            Column(
                Modifier.fillMaxWidth().padding(top = 16.dp, bottom = 8.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Icon(Icons.Outlined.Hiking, null, Modifier.size(65.dp), tint = secondaryLabel())
                Spacer(Modifier.height(16.dp))
                Text(
                    "还没有徒步记录",
                    fontSize = 20.sp,
                    lineHeight = 25.sp,
                    fontWeight = FontWeight.Bold,
                    letterSpacing = 0.sp,
                )
                Spacer(Modifier.height(4.dp))
                Text(
                    "完成第一次徒步后，轨迹和照片会显示在这里。",
                    Modifier.widthIn(max = 235.dp),
                    fontSize = 15.sp,
                    lineHeight = 20.sp,
                    letterSpacing = 0.sp,
                    color = secondaryLabel(),
                    textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                )
                Spacer(Modifier.height(10.dp))
                Box(
                    Modifier.heightIn(min = 44.dp).clickable(role = Role.Button) {
                        push("record-new")
                    },
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        "去记录",
                        Modifier.background(pine, CircleShape)
                            .padding(horizontal = 11.dp, vertical = 4.dp),
                        fontSize = 15.sp,
                        lineHeight = 20.sp,
                        letterSpacing = 0.sp,
                        color = MaterialTheme.colorScheme.onPrimary,
                    )
                }
            }
        }
        rows.forEach { brief ->
            key(brief.owner, brief.id, revision) { RecentActivity(brief, store, formal, push) }
        }
    }
}

private data class RecentPreview(
    val lines: List<List<Pair<Double, Double>>>,
    val photos: List<File>,
    val canBuild: Boolean,
)

private fun loadPreview(store: Store, brief: Hike): RecentPreview? {
    val hike = store.load(brief.id, brief.owner) ?: return null
    val photos =
        (hike.albumPaths + hike.marks.filterNot { it.albumEntry }.flatMap { it.photos })
            .distinct()
            .map { File(it) }
            .filter { it.isFile }
    val lines =
        if (photos.isNotEmpty()) emptyList()
        else
            hike.points.lines().map { line ->
                if (line.size <= 600) line
                else {
                    val step = (line.size + 599) / 600
                    (0 until line.lastIndex step step).map { line[it] } + line.last()
                }
            }
    return RecentPreview(lines, photos, hike.points.size > 1)
}

@Composable
private fun BackupBadge(brief: Hike) {
    val ctx = LocalContext.current
    val key = receiptKey(brief.owner, brief.id)
    val jobs by
        remember(key) { WorkManager.getInstance(ctx).getWorkInfosForUniqueWorkFlow(key) }
            .collectAsState(initial = emptyList())
    val job =
        jobs.firstOrNull { !it.state.isFinished }
            ?: jobs.maxByOrNull {
                it.tags.firstOrNull { tag -> tag.startsWith("queued:") }.orEmpty()
            }
    val label =
        when {
            job?.state == WorkInfo.State.RUNNING -> "同步中"
            job != null && !job.state.isFinished -> "待同步"
            job?.state == WorkInfo.State.FAILED -> "同步失败"
            ctx.receipts().getLong(key, 0) > 0 -> return
            else -> "仅本机"
        }
    Text(label, color = secondaryLabel(), fontSize = 12.sp, lineHeight = 15.sp)
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
private fun RecentActivity(brief: Hike, store: Store, formal: Boolean, push: (String) -> Unit) {
    val preview by
        produceState<RecentPreview?>(null, brief.id, brief.owner) {
            value =
                withContext(Dispatchers.IO) {
                    runCatching { loadPreview(store, brief) }.getOrNull()
                }
        }
    val day =
        remember(brief.start) { Instant.ofEpochMilli(brief.start).atZone(ZoneId.systemDefault()) }
    val title =
        if (brief.activity == "徒步") "${day.monthValue}月${day.dayOfMonth}日 徒步" else brief.activity
    var more by remember { mutableStateOf(false) }
    var sync by rememberSaveable { mutableStateOf(false) }
    fun open() {
        more = false
        push("activity:${brief.id}")
    }
    Row(
        Modifier.fillMaxWidth().padding(bottom = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        val item = preview
        if (item != null) {
            val thumb = Modifier.size(76.dp).clip(RoundedCornerShape(14.dp))
            if (item.photos.isNotEmpty()) {
                val state = rememberPagerState { item.photos.size }
                HorizontalPager(state, modifier = thumb) { page ->
                    AsyncImage(
                        item.photos[page],
                        title,
                        Modifier.fillMaxSize().clickable { open() },
                        contentScale = ContentScale.Crop,
                    )
                }
            } else if (item.lines.isNotEmpty()) {
                RouteLineSample(
                    item.lines,
                    thumb.background(secondaryLabel().copy(.12f)).clickable { open() },
                    MaterialTheme.colorScheme.primary,
                )
            }
        }
        Column(
            Modifier.weight(1f).clickable(role = Role.Button) { open() },
            verticalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(
                    title,
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 17.sp,
                    lineHeight = 21.sp,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                if (formal) Box(Modifier.align(Alignment.CenterVertically)) { BackupBadge(brief) }
            }
            Text(
                day.format(DateTimeFormatter.ofPattern("yyyy年M月d日 HH:mm")),
                fontSize = 15.sp,
                lineHeight = 19.sp,
                color = secondaryLabel(),
            )
            FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                val metric =
                    LocalTextStyle.current.copy(
                        fontSize = 12.sp,
                        lineHeight = 16.sp,
                        fontWeight = FontWeight.Medium,
                        fontFeatureSettings = "tnum",
                    )
                Text("${brief.km} km", style = metric)
                if (brief.totals.hasElevation)
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Outlined.NorthEast, "累计爬升", Modifier.size(13.dp))
                        Text("%.0f m".format(brief.totals.ascent), style = metric)
                    }
                val time = clockString(brief.activeMs)
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(3.dp),
                ) {
                    Icon(Icons.Outlined.Schedule, "时长", Modifier.size(13.dp))
                    Text(if (brief.activeMs >= 3600000) time else "0:$time", style = metric)
                }
            }
        }
        Box {
            IconButton({ more = true }, Modifier.size(44.dp)) {
                Icon(Icons.Outlined.MoreHoriz, "活动操作")
            }
            DropdownMenu(more, { more = false }) {
                DropdownMenuItem(
                    { Text("活动详情") },
                    { open() },
                    leadingIcon = { Icon(Icons.Outlined.Hiking, null) },
                )
                if (item?.canBuild == true)
                    DropdownMenuItem(
                        { Text("生成线路") },
                        {
                            more = false
                            push("activity:generate:${brief.id}")
                        },
                        leadingIcon = { Icon(Icons.Outlined.Map, null) },
                    )
                if (formal)
                    DropdownMenuItem(
                        { Text("私密同步") },
                        {
                            more = false
                            sync = true
                        },
                        leadingIcon = { Icon(Icons.Outlined.Cloud, null) },
                    )
            }
        }
    }
    if (sync && formal)
        ModalBottomSheet(
            onDismissRequest = { sync = false },
            containerColor = MaterialTheme.colorScheme.surface,
        ) {
            Column(
                Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(24.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                Text("私密同步", fontWeight = FontWeight.Bold, fontSize = 20.sp)
                Text(title, color = secondaryLabel())
                CloudActions(brief)
            }
        }
}
