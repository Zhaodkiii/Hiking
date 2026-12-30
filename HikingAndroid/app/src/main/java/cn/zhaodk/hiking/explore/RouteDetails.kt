package cn.zhaodk.hiking.explore

import android.content.ClipData
import android.content.ClipboardManager
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.CompareArrows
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
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.work.WorkInfo
import androidx.work.WorkManager
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.tr
import kotlin.math.*
import kotlinx.coroutines.*
import org.json.JSONObject

@Composable
internal fun DetailHeader(
    title: String,
    back: () -> Unit,
    actions: @Composable RowScope.() -> Unit = {},
) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 5.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        IconButton(back) {
            Icon(Icons.Outlined.ChevronLeft, tr("返回", "Back"), Modifier.size(28.dp))
        }
        Text(
            title,
            Modifier.weight(1f),
            fontWeight = FontWeight.SemiBold,
            fontSize = 17.sp,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        actions()
    }
}

@Composable
internal fun SectionTitle(title: String) {
    Text(
        title,
        fontSize = 22.sp,
        fontWeight = FontWeight.Bold,
        color = MaterialTheme.colorScheme.onSurface,
    )
}

@Composable
private fun Metrics(route: Route) {
    @Composable
    fun RowScope.Metric(label: String, value: String, unit: String = "") {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Row(verticalAlignment = Alignment.Bottom) {
                Text(
                    value,
                    fontSize = if (value.length > 7) 17.sp else 22.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                    lineHeight = 27.sp,
                )
                if (unit.isNotEmpty()) Text(" $unit", color = muted(), fontSize = 15.sp)
            }
            Text(label, fontSize = 12.sp, color = muted())
        }
    }
    Row(Modifier.fillMaxWidth()) {
        Metric(tr("全程", "Distance"), route.kilometers.removeSuffix(" km"), "km")
        Metric(
            tr("爬升", "Ascent"),
            route.ascent?.toString() ?: "—",
            if (route.ascent != null) "m" else "",
        )
        Metric(
            tr("参考用时", "Duration"),
            durationLabel(route.duration, java.util.Locale.getDefault().language == "zh"),
        )
    }
}

@Composable
private fun Elevation(route: Route) {
    val samples = remember(route) { route.elevation.flatten() }
    if (samples.isEmpty()) return
    var selected by remember(route) { mutableStateOf<Pair<Double, Double>?>(null) }
    val length = samples.maxOf { it.first }.coerceAtLeast(1.0)
    val low = samples.minOf { it.second }
    val high = samples.maxOf { it.second }
    val color = pine()
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
        Text(tr("海拔", "Elevation"), fontWeight = FontWeight.Bold)
        Text(
            selected?.let { "%.2f km · %.0f m".format(it.first / 1000, it.second) }
                ?: "%.0f – %.0f m".format(low, high),
            color = muted(),
            fontSize = 14.sp,
        )
    }
    Canvas(
        Modifier.fillMaxWidth()
            .height(110.dp)
            .pointerInput(route) {
                detectTapGestures { pos ->
                    selected = samples.minByOrNull { abs(it.first - pos.x / size.width * length) }
                }
            }
            .pointerInput(route) {
                detectDragGestures { event, _ ->
                    selected =
                        samples.minByOrNull {
                            abs(it.first - event.position.x / size.width * length)
                        }
                }
            }
    ) {
        fun x(value: Double) = (size.width * value / length).toFloat()
        fun y(value: Double) =
            (size.height * (.94 - .88 * (value - low) / (high - low).coerceAtLeast(1.0))).toFloat()
        repeat(4) { i ->
            val xx = size.width * i / 4
            drawLine(
                color.copy(.22f),
                Offset(xx, 0f),
                Offset(xx, size.height),
                pathEffect =
                    androidx.compose.ui.graphics.PathEffect.dashPathEffect(floatArrayOf(4f, 6f)),
            )
        }
        for (segment in route.elevation) {
            if (segment.isEmpty()) continue
            val path =
                Path().apply {
                    moveTo(x(segment.first().first), y(segment.first().second))
                    segment.drop(1).forEach { (distance, height) -> lineTo(x(distance), y(height)) }
                }
            drawPath(path, color, style = Stroke(2.dp.toPx()))
            path.lineTo(x(segment.last().first), size.height)
            path.lineTo(x(segment.first().first), size.height)
            path.close()
            drawPath(path, Brush.verticalGradient(listOf(color.copy(.55f), Color.Transparent)))
        }
        selected?.let {
            drawLine(color, Offset(x(it.first), 0f), Offset(x(it.first), size.height), 1.dp.toPx())
            drawCircle(color, 4.dp.toPx(), Offset(x(it.first), y(it.second)))
        }
    }
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
        repeat(5) { idx ->
            Text(
                if (idx == 0) "0"
                else "%.1f".format(length * idx / 4000.0) + if (idx == 4) " km" else "",
                fontSize = 11.sp,
                lineHeight = 15.sp,
                color = muted(),
            )
        }
    }
}

@Composable
private fun RouteMap(
    route: Route,
    lines: List<List<LatLon>>,
    offline: Boolean,
    revision: Int,
    modifier: Modifier,
    onExpand: (() -> Unit)? = null,
) {
    var selected by remember(route) { mutableStateOf<JSONObject?>(null) }
    val pins =
        remember(route, lines) {
            buildList {
                val start = lines.firstOrNull()?.firstOrNull()
                val end = lines.lastOrNull()?.lastOrNull()
                val closed = start != null && end != null && isClosedTrail(start, end)
                if (start != null)
                    add(
                        MapPin(
                            "start",
                            start,
                            if (closed) tr("起终点", "Start / end") else tr("起点", "Start"),
                            endpoint = true,
                        )
                    )
                if (!closed && end != null)
                    add(MapPin("end", end, tr("终点", "End"), endpoint = true))
                route.waypoints.forEach { item ->
                    item.coords()?.let {
                        add(MapPin(item.text("id"), it, item.text("name"), waypoint = true))
                    }
                }
            }
        }
    Box(modifier) {
        val context = LocalContext.current
        val file = remember(revision, route.version) { referenceRaster(context, route.version) }
        key(revision) {
            TrailMap(
                Modifier.fillMaxSize(),
                lines = lines,
                lineColors = lines.map { 0xff204730.toInt() },
                pins = pins,
                offline = offline,
                offlineFile = file,
                onPin = { id -> selected = route.waypoints.find { it.text("id") == id } },
                onTap = { selected = null },
            )
        }
        if (onExpand != null)
            Box(Modifier.align(Alignment.BottomEnd).padding(10.dp)) {
                RoundAction(Icons.Outlined.OpenInFull, tr("展开地图", "Full screen map"), onExpand, 44)
            }
        selected?.let { marker ->
            Surface(
                Modifier.align(Alignment.BottomCenter).padding(16.dp),
                shape = RoundedCornerShape(15.dp),
                shadowElevation = 4.dp,
            ) {
                Row(Modifier.padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(marker.text("name"), fontWeight = FontWeight.Bold)
                        if (!marker.isNull("distance_from_start_m"))
                            Text(
                                tr("距起点 ", "From start ") +
                                    "%.2f km"
                                        .format(marker.optDouble("distance_from_start_m") / 1000)
                            )
                        Text(marker.text("description"), maxLines = 3, color = muted())
                    }
                    val context = LocalContext.current
                    IconButton({
                        marker.coords()?.let { context.directions(it, marker.text("name")) }
                    }) {
                        Icon(Icons.Outlined.NearMe, tr("到这去", "Directions"))
                    }
                    IconButton({ selected = null }) {
                        Icon(Icons.Outlined.Close, tr("关闭", "Close"))
                    }
                }
            }
        }
    }
}

@Composable
private fun Preparation(route: Route, lines: List<List<LatLon>>) {
    val context = LocalContext.current
    SectionTitle(tr("如何到达", "Getting there"))
    val start = lines.firstOrNull()?.firstOrNull()
    val end = lines.lastOrNull()?.lastOrNull()
    listOf(tr("起点", "Start") to start, tr("终点", "End") to end).forEach { (title, point) ->
        if (point != null) {
            val text = "%.5f, %.5f".format(java.util.Locale.ROOT, point.first, point.second)
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text("$title  $text", Modifier.weight(1f))
                IconButton({
                    context
                        .getSystemService(ClipboardManager::class.java)
                        ?.setPrimaryClip(ClipData.newPlainText(title, text))
                }) {
                    Icon(Icons.Outlined.ContentCopy, tr("复制坐标", "Copy coordinates"))
                }
            }
        }
    }
    SectionTitle(tr("行前须知", "Before you go"))
    Text(
        tr(
            "路况、补水及下撤点尚未核实。出发前请确认实际情况。",
            "Check trail conditions, water sources and exit routes before setting out.",
        ),
        Modifier.fillMaxWidth()
            .background(Color(0xffcf7a1b).copy(.11f), RoundedCornerShape(14.dp))
            .padding(14.dp),
    )
    route.waypoints.forEach { point ->
        Row(
            Modifier.fillMaxWidth()
                .clickable { point.coords()?.let { context.directions(it, point.text("name")) } }
                .padding(vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                when (point.text("category")) {
                    "water" -> Icons.Outlined.WaterDrop
                    "danger",
                    "hazard" -> Icons.Outlined.WarningAmber
                    else -> Icons.Outlined.Place
                },
                null,
            )
            Column(Modifier.weight(1f).padding(horizontal = 8.dp)) {
                Text(point.text("name"), fontWeight = FontWeight.Medium)
                if (point.text("description").isNotBlank())
                    Text(point.text("description"), color = muted())
            }
            Icon(Icons.Outlined.NearMe, tr("到这去", "Directions"))
        }
    }
}

@Composable
internal fun RouteDetail(
    initial: Route,
    store: RouteStore,
    actions: TrailActions,
    onBack: () -> Unit,
) {
    val context = LocalContext.current
    val manager = remember(context) { WorkManager.getInstance(context) }
    var route by remember(initial) { mutableStateOf(initial) }
    var full by remember(initial) { mutableStateOf<List<List<LatLon>>?>(null) }
    var installed by remember(initial) { mutableStateOf(store.has(initial)) }
    var failed by remember(initial) { mutableStateOf(false) }
    var geometryIssue by remember(initial) { mutableStateOf("") }
    var retry by remember { mutableIntStateOf(0) }
    val state by
        remember(initial.version) { manager.downloadState(initial.version) }.collectAsState(null)
    val download = state?.takeIf { !it.state.isFinished }
    val percent = (download?.progress?.getInt("progress", 0) ?: 0) / 100f
    var unmetered by remember { mutableStateOf(true) }
    var started by remember { mutableStateOf(false) }
    var offlineDialog by remember { mutableStateOf(store.pending(initial)) }
    var compare by remember { mutableStateOf(false) }
    var map by remember { mutableStateOf(false) }
    var more by remember { mutableStateOf(false) }
    var rasterRevision by remember { mutableIntStateOf(0) }
    var raster by
        remember(initial.version) {
            mutableStateOf(referenceRaster(context, initial.version) != null)
        }
    val isDemo = route.json.optBoolean("demo")
    val complete = route.json.text("coverage") == "complete"
    val lines = full ?: route.preview
    val title =
        route.title.replaceFirst(Regex("^\\d{4}-\\d{2}-\\d{2}\\s*"), "").ifBlank { route.title }
    val header = route.placeId.isNotEmpty() && complete && !isDemo
    val start =
        route.waypoints.firstOrNull { it.text("category") == "start" }?.coords()
            ?: lines.firstOrNull()?.firstOrNull()
    BackHandler {
        when {
            more -> more = false
            map -> map = false
            else -> onBack()
        }
    }
    if (store.revoked(initial.version)) {
        Surface(Modifier.fillMaxSize()) {
            Column(Modifier.safeDrawingPadding()) {
                DetailHeader(initial.title, onBack)
                Text(
                    tr("此版本已下架，暂时无法使用。", "This version is no longer available."),
                    Modifier.padding(18.dp),
                )
            }
        }
        return
    }
    LaunchedEffect(initial, retry) {
        failed = false
        try {
            val meta = store.route(initial)
            route = meta
            full = store.reference(meta)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            geometryIssue =
                if (
                    e is cn.zhaodk.hiking.core.ApiError &&
                        (e.code == "OSS_CONFIGURATION_ERROR" ||
                            e.message == "OSS_CONFIGURATION_ERROR")
                )
                    "OSS_CONFIGURATION_ERROR"
                else tr("完整轨迹暂不可用，当前显示预览。", "Complete track unavailable. Showing preview.")
            failed = true
        }
    }
    LaunchedEffect(state?.id, state?.state) {
        when (state?.state) {
            WorkInfo.State.SUCCEEDED ->
                if (!installed && store.has(initial)) {
                    installed = true
                    retry++
                    if (started) context.message(tr("线路已下载", "Route saved offline"))
                    started = false
                }
            WorkInfo.State.FAILED ->
                if (started) {
                    context.message(
                        tr("下载失败，请检查网络、空间和版本", "Check network, storage and route availability")
                    )
                    started = false
                }
            else -> Unit
        }
    }
    val list = rememberLazyListState()
    val showHeader = header && actions.plan != null
    val toolbarDistance =
        with(androidx.compose.ui.platform.LocalDensity.current) {
            (if (showHeader) 245.dp else 60.dp).roundToPx()
        }
    val compact by
        remember(toolbarDistance) {
            derivedStateOf {
                list.firstVisibleItemIndex > 0 ||
                    list.firstVisibleItemScrollOffset > toolbarDistance
            }
        }
    val inset = Modifier.fillMaxWidth().padding(horizontal = 14.dp)
    var expanded by remember { mutableStateOf(false) }
    Surface(Modifier.fillMaxSize()) {
        Column(Modifier.navigationBarsPadding()) {
            if (more) {
                Box(Modifier.statusBarsPadding()) {
                    DetailHeader(tr("行前准备", "Prepare"), { more = false })
                }
                Column(
                    Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(18.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Preparation(route, lines)
                }
            } else {
                Box(Modifier.weight(1f).fillMaxWidth()) {
                    if (map) RouteMap(route, lines, raster, rasterRevision, Modifier.fillMaxSize())
                    else
                        LazyColumn(
                            Modifier.fillMaxSize(),
                            state = list,
                            contentPadding = PaddingValues(bottom = 26.dp),
                            verticalArrangement = Arrangement.spacedBy(14.dp),
                        ) {
                            item {
                                if (showHeader) PlazaDays(route.placeId, route.version, actions)
                                else
                                    Spacer(
                                        Modifier.padding(top = cn.zhaodk.hiking.trailInset())
                                            .height(54.dp)
                                    )
                                Column(
                                    Modifier.fillMaxWidth()
                                        .offset(y = if (showHeader) (-18).dp else 0.dp)
                                        .background(
                                            MaterialTheme.colorScheme.surface,
                                            RoundedCornerShape(topStart = 22.dp, topEnd = 22.dp),
                                        )
                                        .padding(horizontal = 18.dp)
                                        .padding(top = 16.dp),
                                    verticalArrangement = Arrangement.spacedBy(15.dp),
                                ) {
                                    Row(
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(9.dp),
                                    ) {
                                        Column(
                                            Modifier.weight(1f),
                                            verticalArrangement = Arrangement.spacedBy(4.dp),
                                        ) {
                                            Row(
                                                verticalAlignment = Alignment.CenterVertically,
                                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                                            ) {
                                                Text(
                                                    title,
                                                    Modifier.weight(1f, fill = false),
                                                    fontSize = 26.sp,
                                                    lineHeight = 32.sp,
                                                    fontWeight = FontWeight.Bold,
                                                )
                                                Text(
                                                    route.difficulty,
                                                    Modifier.background(
                                                            pine().copy(.10f),
                                                            CircleShape,
                                                        )
                                                        .padding(
                                                            horizontal = 10.dp,
                                                            vertical = 5.dp,
                                                        ),
                                                    color = pine(),
                                                    fontSize = 12.sp,
                                                    fontWeight = FontWeight.Bold,
                                                )
                                            }
                                            val style =
                                                when (route.json.text("route_type")) {
                                                    "loop" -> tr("环线", "Loop")
                                                    "out_and_back" -> tr("往返", "Out and back")
                                                    "point_to_point" -> tr("穿越", "Point to point")
                                                    else -> ""
                                                }
                                            Text(
                                                listOf(route.placeName, style)
                                                    .filter { it.isNotEmpty() }
                                                    .joinToString(" · "),
                                                color = muted(),
                                                fontSize = 14.sp,
                                            )
                                        }
                                        if (showHeader)
                                            InviteButton(route.placeId, route.version, actions)
                                    }
                                    Metrics(route)
                                }
                            }
                            if (isDemo || !complete || failed)
                                item {
                                    Column(
                                        inset,
                                        verticalArrangement = Arrangement.spacedBy(5.dp),
                                    ) {
                                        if (isDemo)
                                            Row(
                                                verticalAlignment = Alignment.CenterVertically,
                                                horizontalArrangement = Arrangement.spacedBy(5.dp),
                                            ) {
                                                Icon(
                                                    Icons.Outlined.Info,
                                                    null,
                                                    Modifier.size(15.dp),
                                                    tint = muted(),
                                                )
                                                Text(
                                                    tr(
                                                        "示意线路 · 不可用于实地参考",
                                                        "Demo route · do not follow",
                                                    ),
                                                    color = muted(),
                                                    fontSize = 13.sp,
                                                )
                                            }
                                        if (!complete)
                                            Text(
                                                tr("部分线路", "Partial route"),
                                                color = Color(0xffb86c21),
                                                fontSize = 13.sp,
                                            )
                                        if (failed) {
                                            Text(geometryIssue, fontSize = 13.sp, color = muted())
                                            Text(
                                                tr("重新加载", "Reload"),
                                                Modifier.clickable { retry++ }
                                                    .padding(vertical = 4.dp),
                                                fontSize = 13.sp,
                                                fontWeight = FontWeight.SemiBold,
                                                color = pine(),
                                            )
                                        }
                                    }
                                }
                            if (!failed && full == null) item { LinearProgressIndicator(inset) }
                            if (lines.isNotEmpty())
                                item {
                                    RouteMap(
                                        route,
                                        lines,
                                        raster,
                                        rasterRevision,
                                        inset.height(236.dp).clip(RoundedCornerShape(20.dp)),
                                    ) {
                                        map = true
                                    }
                                }
                            if (route.elevation.isNotEmpty())
                                item {
                                    Column(
                                        inset,
                                        verticalArrangement = Arrangement.spacedBy(8.dp),
                                    ) {
                                        Elevation(route)
                                    }
                                }
                            else
                                item {
                                    Text(
                                        tr("暂无海拔数据", "No elevation data"),
                                        inset,
                                        color = muted(),
                                        fontSize = 13.sp,
                                    )
                                }
                            if (route.json.text("description").isNotBlank())
                                item {
                                    Column(inset) {
                                        ActionDisclosure(tr("线路说明", "Description"), expanded) {
                                            expanded = !expanded
                                        }
                                        if (expanded)
                                            Text(route.json.text("description"), color = muted())
                                    }
                                }
                            if (route.photos.isNotEmpty() || route.waypoints.isNotEmpty())
                                item { Column(inset) { TrailPhotos(route, store) } }
                            if (route.placeId.isNotBlank())
                                item {
                                    Column(
                                        inset,
                                        verticalArrangement = Arrangement.spacedBy(12.dp),
                                    ) {
                                        Forecast(route.placeId)
                                    }
                                }
                            if (!isDemo && actions.plan != null)
                                item {
                                    Box(inset) {
                                        cn.zhaodk.hiking.social.PublisherRow(
                                            route.version,
                                            route.id,
                                            route.photos.map { it.text("file_id") },
                                            actions.plan,
                                        )
                                    }
                                }
                            if (route.number > 1)
                                item {
                                    TextButton({ compare = true }, inset) {
                                        Icon(Icons.AutoMirrored.Outlined.CompareArrows, null)
                                        Text(tr("版本对比", "Compare versions"))
                                    }
                                }
                        }
                    Row(
                        Modifier.fillMaxWidth()
                            .background(
                                if (compact && !map) MaterialTheme.colorScheme.surface.copy(.96f)
                                else Color.Transparent
                            )
                            .padding(top = cn.zhaodk.hiking.trailInset())
                            .padding(horizontal = 14.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        RoundAction(
                            Icons.Outlined.ChevronLeft,
                            tr("返回", "Back"),
                            { if (map) map = false else onBack() },
                            44,
                        )
                        if (compact && !map)
                            Text(
                                title,
                                Modifier.weight(1f).padding(horizontal = 8.dp),
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                fontWeight = FontWeight.Bold,
                            )
                        else Spacer(Modifier.weight(1f))
                        Surface(
                            shape = CircleShape,
                            color = MaterialTheme.colorScheme.surface.copy(.88f),
                            border = BorderStroke(.5.dp, Color.Gray.copy(.26f)),
                        ) {
                            Row {
                                Favorite(route, actions.profile)
                                IconButton({
                                    context.shareText(
                                        listOf(
                                                title,
                                                route.placeName,
                                                route.summary,
                                                route.json.text("description"),
                                            )
                                            .filter { it.isNotBlank() }
                                            .joinToString("\n")
                                    )
                                }) {
                                    Icon(
                                        Icons.Outlined.IosShare,
                                        tr("分享线路", "Share route"),
                                        tint = pine(),
                                    )
                                }
                                IconButton({ more = true }) {
                                    Icon(Icons.Outlined.Info, tr("行前准备", "Prepare"), tint = pine())
                                }
                            }
                        }
                    }
                }
                if (download != null)
                    LinearProgressIndicator(
                        progress = { percent },
                        modifier = Modifier.fillMaxWidth(),
                    )
                HorizontalDivider()
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 9.dp),
                    horizontalArrangement = Arrangement.spacedBy(9.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (!isDemo)
                        IconButton({ offlineDialog = true }) {
                            Icon(
                                if (installed) Icons.Outlined.CheckCircle
                                else Icons.Outlined.Download,
                                tr("离线使用", "Use offline"),
                            )
                        }
                    if (start != null && !isDemo)
                        FilledTonalButton(
                            { context.directions(start, title) },
                            Modifier.weight(1f).heightIn(min = 48.dp),
                            colors =
                                ButtonDefaults.filledTonalButtonColors(
                                    containerColor = pine().copy(.10f),
                                    contentColor = pine(),
                                ),
                            contentPadding = PaddingValues(8.dp),
                        ) {
                            Icon(Icons.Outlined.NearMe, null, Modifier.size(18.dp))
                            Text(tr("去起点", "Directions"))
                        }
                    Button(
                        { full?.let { actions.record(route.track(it)) } },
                        Modifier.weight(1f).heightIn(min = 48.dp),
                        enabled = full != null && !isDemo,
                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xff204730)),
                        contentPadding = PaddingValues(8.dp),
                    ) {
                        Icon(Icons.Outlined.Map, null, Modifier.size(18.dp))
                        Text(tr("设为参考线", "Follow route"))
                    }
                }
            }
        }
    }
    if (compare) CompareVersions(route, lines, store) { compare = false }
    if (offlineDialog)
        AlertDialog(
            onDismissRequest = { offlineDialog = false },
            title = { Text(tr("离线使用", "Use offline")) },
            text = {
                Column(
                    Modifier.verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(tr("$title · 第 ${route.number} 版", "$title · v${route.number}"))
                    Text(
                        tr(
                            "离线线路包含轨迹、路点和缩略图。下载完成后可单独导入本线路的离线底图。",
                            "The route includes the track, waypoints and thumbnails. Import a separate basemap after download.",
                        )
                    )
                    if (!installed && download == null)
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(tr("仅在非计费网络下载", "Unmetered networks only"), Modifier.weight(1f))
                            Switch(unmetered, { unmetered = it })
                        }
                    if (download != null)
                        Text(
                            if (download.state == WorkInfo.State.RUNNING) tr("正在下载", "Downloading")
                            else tr("等待网络恢复或重试", "Waiting for a connection or retry")
                        )
                    if (installed)
                        RouteBasemap(route, store, lines) { use ->
                            rasterRevision++
                            raster = use
                        }
                    if (
                        context.rasterMap().exists() ||
                            referenceRaster(context, route.version) != null
                    )
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(tr("使用离线底图", "Use offline basemap"), Modifier.weight(1f))
                            Switch(raster, { raster = it })
                        }
                }
            },
            confirmButton = {
                when {
                    download != null ->
                        TextButton({
                            manager.cancelUniqueWork(downloadName(route.version))
                            offlineDialog = false
                        }) {
                            Text(tr("暂停下载", "Pause download"))
                        }
                    installed ->
                        TextButton({ offlineDialog = false }) { Text(tr("已下载", "Downloaded")) }
                    else ->
                        TextButton({
                            started = true
                            manager.enqueueRoute(route, unmetered)
                            offlineDialog = false
                        }) {
                            Text(
                                if (store.pending(route)) tr("继续下载", "Resume download")
                                else tr("下载线路", "Download")
                            )
                        }
                }
            },
            dismissButton = { TextButton({ offlineDialog = false }) { Text(tr("关闭", "Close")) } },
        )
}

@Composable
private fun CompareVersions(
    route: Route,
    lines: List<List<LatLon>>,
    store: RouteStore,
    close: () -> Unit,
) {
    var previous by remember { mutableStateOf<Route?>(null) }
    var oldLines by remember { mutableStateOf<List<List<LatLon>>>(emptyList()) }
    var mode by remember { mutableIntStateOf(0) }
    var refresh by remember { mutableIntStateOf(0) }
    var failed by remember { mutableStateOf(false) }
    LaunchedEffect(route.version, refresh) {
        failed = false
        try {
            val number = route.number - 1
            val saved = store.downloaded().firstOrNull { it.id == route.id && it.number == number }
            val before =
                if (saved != null) store.route(saved)
                else Route(Api.get("hiking/routes/${route.id}/versions/$number/"))
            require(
                before.id == route.id && before.number == number && before.version != route.version
            )
            previous = before
            oldLines = before.preview
            if (before.preview.isEmpty()) oldLines = store.reference(before)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        }
    }
    BackHandler { close() }
    Surface(Modifier.fillMaxSize()) {
        Column(Modifier.safeDrawingPadding()) {
            DetailHeader(tr("版本对比", "Compare versions"), close)
            Column(
                Modifier.verticalScroll(rememberScrollState()).padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                if (failed) TextButton({ refresh++ }) { Text(tr("重新加载版本", "Reload versions")) }
                val old = previous
                if (old == null && !failed) LinearProgressIndicator(Modifier.fillMaxWidth())
                if (old != null) {
                    SectionTitle(tr("轨迹变化", "Track changes"))
                    Segments(
                        listOf(tr("两版轨迹", "Both"), tr("仅旧版", "Older"), tr("仅新版", "Newer")),
                        mode,
                    ) {
                        mode = it
                    }
                    val earlier = Color(0xffd06a20)
                    val latest = Color(0xff2870cd)
                    val bounds = remember(oldLines, lines) { (oldLines + lines).flatten() }
                    if (oldLines.isNotEmpty() && lines.isNotEmpty())
                        Canvas(
                            Modifier.fillMaxWidth()
                                .height(224.dp)
                                .background(Color.Gray.copy(.10f), RoundedCornerShape(14.dp))
                        ) {
                            val y0 = bounds.minOf { it.first }
                            val x0 = bounds.minOf { it.second }
                            val k = cos(Math.toRadians(y0))
                            val w = max(1e-7, (bounds.maxOf { it.second } - x0) * k)
                            val h = max(1e-7, bounds.maxOf { it.first } - y0)
                            val scale = min(size.width / w, size.height / h) * .88
                            fun drawLines(
                                segments: List<List<LatLon>>,
                                color: Color,
                                dashed: Boolean,
                            ) {
                                segments.forEach { segment ->
                                    val path = Path()
                                    segment.forEachIndexed { i, point ->
                                        val x =
                                            (size.width / 2 +
                                                    ((point.second - x0) * k - w / 2) * scale)
                                                .toFloat()
                                        val y =
                                            (size.height / 2 - (point.first - y0 - h / 2) * scale)
                                                .toFloat()
                                        if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
                                    }
                                    val effect =
                                        if (!dashed) null
                                        else
                                            androidx.compose.ui.graphics.PathEffect.dashPathEffect(
                                                floatArrayOf(8.dp.toPx(), 5.dp.toPx())
                                            )
                                    drawPath(
                                        path,
                                        color,
                                        style = Stroke(3.dp.toPx(), pathEffect = effect),
                                    )
                                }
                            }
                            if (mode != 1) drawLines(lines, latest, false)
                            if (mode != 2) drawLines(oldLines, earlier, true)
                        }
                    Text(tr("第 ${old.number} 版 · 虚线", "v${old.number} · dashed"), color = earlier)
                    Text(tr("第 ${route.number} 版 · 实线", "v${route.number} · solid"), color = latest)
                    SectionTitle(tr("线路资料", "Route information"))
                    listOf(old, route).forEach { item ->
                        Text("v${item.number} · ${item.title}", fontWeight = FontWeight.Bold)
                        Metrics(item)
                        Text(
                            item.difficulty +
                                " · " +
                                tr(
                                    "${item.waypoints.size} 个点位",
                                    "${item.waypoints.size} waypoints",
                                ),
                            color = muted(),
                        )
                        HorizontalDivider()
                    }
                }
            }
        }
    }
}

@Composable
internal fun ActionDisclosure(title: String, open: Boolean, click: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable(onClick = click).padding(vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            title,
            Modifier.weight(1f),
            fontWeight = FontWeight.SemiBold,
            fontSize = 17.sp,
            color = pine(),
        )
        Icon(if (open) Icons.Outlined.ExpandLess else Icons.Outlined.ChevronRight, null)
    }
}

@Composable
internal fun InviteButton(destination: String, version: String?, actions: TrailActions) {
    val navigate = actions.plan ?: return
    val color = if (version == null) Color(0xffdff4e5) else Color(0xff204730)
    Button(
        {
            if (Api.userId == null || Api.guest) navigate("signin")
            else navigate("new:$destination:${version.orEmpty()}")
        },
        modifier = Modifier.heightIn(min = 34.dp),
        contentPadding = PaddingValues(15.dp, 4.dp),
        colors =
            ButtonDefaults.buttonColors(
                containerColor = color,
                contentColor = if (version == null) Color(0xff08603c) else Color.White,
            ),
    ) {
        Icon(Icons.Outlined.Add, null, Modifier.size(20.dp))
        Spacer(Modifier.width(5.dp))
        Text(tr("约伴", "Invite"), fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
    }
}

@Composable
private fun TrailPhotos(route: Route, store: RouteStore) {
    var points by remember { mutableStateOf(false) }
    var album by remember { mutableStateOf<Int?>(null) }
    val context = LocalContext.current
    val labels =
        remember(route) {
            route.waypoints
                .flatMap { point ->
                    val meters = point.optDouble("distance_from_start_m")
                    val prefix =
                        when {
                            !meters.isFinite() -> ""
                            meters < 1000 ->
                                tr("距起点 %.0f m  ", "%.0f m from start  ").format(meters)
                            else ->
                                tr("距起点 %.2f km  ", "%.2f km from start  ").format(meters / 1000)
                        }
                    point.rows("photos").map { photo ->
                        photo.text("file_id") to prefix + point.text("name")
                    }
                }
                .toMap()
        }
    if (route.photos.isNotEmpty()) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            SectionTitle(tr("沿途", "Along the trail"))
            Spacer(Modifier.weight(1f))
            TextButton({ album = 0 }) {
                Text(tr("全部 ${route.photos.size} 张  ›", "All ${route.photos.size} photos  ›"))
            }
        }
        LazyRow(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            items(route.photos.size) { index ->
                Box(
                    Modifier.size(290.dp, 146.dp).clip(RoundedCornerShape(17.dp)).clickable {
                        album = index
                    },
                    contentAlignment = Alignment.Center,
                ) {
                    RoutePhoto(store, route, index, false)
                    labels[route.photos[index].text("file_id")]?.let { label ->
                        Text(
                            label,
                            Modifier.align(Alignment.BottomStart)
                                .fillMaxWidth()
                                .background(
                                    Brush.verticalGradient(
                                        listOf(Color.Transparent, Color.Black.copy(.68f))
                                    )
                                )
                                .padding(12.dp),
                            color = Color.White,
                            fontWeight = FontWeight.Bold,
                        )
                    }
                }
            }
        }
    }
    if (route.waypoints.isNotEmpty()) {
        ActionDisclosure(
            tr("沿途标记（${route.waypoints.size}）", "Waypoints (${route.waypoints.size})"),
            points,
        ) {
            points = !points
        }
        if (points)
            route.waypoints.forEach { item ->
                Row(
                    Modifier.fillMaxWidth()
                        .clickable {
                            item.coords()?.let { context.directions(it, item.text("name")) }
                        }
                        .padding(vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(Modifier.weight(1f)) {
                        Text(item.text("name"), fontWeight = FontWeight.Bold)
                        if (item.text("description").isNotBlank())
                            Text(item.text("description"), color = muted())
                    }
                    Icon(Icons.Outlined.NearMe, tr("导航前往", "Directions"))
                }
            }
    }
    album?.let { first ->
        androidx.compose.ui.window.Dialog(
            onDismissRequest = { album = null },
            properties =
                androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false),
        ) {
            Column(
                Modifier.fillMaxSize()
                    .background(MaterialTheme.colorScheme.surface)
                    .safeDrawingPadding()
            ) {
                DetailHeader(tr("沿途实景", "Trail photos"), { album = null })
                PhotoPages(
                    route.photos.size,
                    Modifier.fillMaxWidth().weight(1f),
                    initial = first,
                ) { i, _ ->
                    RoutePhoto(store, route, i, true)
                }
                LazyRow(
                    Modifier.padding(vertical = 10.dp),
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    items(route.photos.size) { i ->
                        Box(
                            Modifier.size(72.dp).clip(RoundedCornerShape(10.dp)).clickable {
                                album = i
                            },
                            contentAlignment = Alignment.Center,
                        ) {
                            RoutePhoto(store, route, i, false)
                        }
                    }
                }
            }
        }
    }
}
