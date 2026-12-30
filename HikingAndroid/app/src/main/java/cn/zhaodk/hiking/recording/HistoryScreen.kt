package cn.zhaodk.hiking.recording

import android.content.*
import android.net.Uri
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.activity.compose.*
import androidx.activity.result.contract.ActivityResultContracts.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ShowChart
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.*
import cn.zhaodk.hiking.explore.*
import coil.compose.AsyncImage
import java.io.File
import java.util.*
import kotlin.math.roundToInt
import kotlinx.coroutines.*
import org.json.JSONArray
import org.json.JSONObject

@Composable
fun HistoryScreen(
    onClose: () -> Unit,
    onRecord: (List<Pair<Double, Double>>) -> Unit,
    onCloud: (() -> Unit)? = null,
    onPlans: (() -> Unit)? = null,
    importOnOpen: Boolean = false,
) {
    val session by Api.session.collectAsState()
    val owner = session?.optString("user_id").orEmpty()
    RecordTheme {
        key(owner) { HistoryContent(owner, onClose, onRecord, onCloud, onPlans, importOnOpen) }
    }
}

@Composable
private fun HistoryContent(
    owner: String,
    onClose: () -> Unit,
    onRecord: (List<Pair<Double, Double>>) -> Unit,
    onCloud: (() -> Unit)?,
    onPlans: (() -> Unit)?,
    importOnOpen: Boolean,
) {
    val context = LocalContext.current
    val store = remember { Store.get(context) }
    val scope = rememberCoroutineScope()
    val revision by store.historyRevision.collectAsState()
    var records by remember { mutableStateOf<List<Hike>>(emptyList()) }
    var draft by remember { mutableStateOf<String?>(null) }
    var library by rememberSaveable { mutableStateOf(false) }
    var fullList by rememberSaveable { mutableStateOf(false) }
    var details by remember { mutableStateOf<Hike?>(null) }
    var privacy by remember { mutableStateOf(false) }
    var offline by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("") }
    var search by rememberSaveable { mutableStateOf("") }
    LaunchedEffect(owner, revision) {
        try {
            withContext(Dispatchers.IO) { store.list(owner) to store.draft(owner)?.id }
                .let { (all, open) ->
                    records = all
                    draft = open
                }
        } catch (_: Exception) {
            message = tr("无法读取本地记录", "Could not load activities")
        }
    }
    fun open(hike: Hike) {
        if (busy) return
        busy = true
        scope.launch {
            try {
                details = withContext(Dispatchers.IO) { store.load(hike.id, owner) }
            } catch (_: Exception) {
                message = tr("无法读取活动", "Could not load activity")
            } finally {
                busy = false
            }
        }
    }
    val loadFile =
        rememberLauncherForActivityResult(OpenDocument()) { uri ->
            if (uri != null) {
                busy = true
                scope.launch {
                    try {
                        details =
                            withContext(Dispatchers.IO) {
                                val source = context.contentResolver
                                val name =
                                    source
                                        .query(
                                            uri,
                                            arrayOf(OpenableColumns.DISPLAY_NAME),
                                            null,
                                            null,
                                            null,
                                        )
                                        ?.use { if (it.moveToFirst()) it.getString(0) else null }
                                        ?.substringBeforeLast('.') ?: tr("导入线路", "Imported route")
                                val record =
                                    source.openInputStream(uri)!!.use {
                                        TrackFiles.importRoute(it, owner, name)
                                    }
                                store.save(record)
                                record
                            }
                        library = true
                    } catch (_: Exception) {
                        message =
                            tr(
                                "无法读取线路。请选择有效的 GPX、KML 或 KMZ。",
                                "Choose a valid GPX, KML or KMZ file.",
                            )
                    } finally {
                        busy = false
                    }
                }
            }
        }
    var opened by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(importOnOpen) {
        if (importOnOpen && !opened) {
            opened = true
            library = true
            loadFile.launch(arrayOf("*/*"))
        }
    }
    var showActions by rememberSaveable { mutableStateOf(false) }
    val standalone = onCloud != null || importOnOpen
    val galleryState = androidx.compose.runtime.saveable.rememberSaveableStateHolder()
    fun back() {
        if (fullList) fullList = false else if (showActions) showActions = false else onClose()
    }
    BackHandler { back() }
    val current = details
    if (current != null) {
        ActivityDetails(current, { details = null }, onRecord)
        return
    }
    if (offline) {
        BackHandler { offline = false }
        SavedRoutes(onRecord = onRecord, onBack = { offline = false })
        return
    }
    if (standalone && !showActions) {
        galleryState.SaveableStateProvider("history.main") {
            HistoryGallery(
                records,
                owner,
                busy,
                message,
                onClose,
                { loadFile.launch(arrayOf("*/*")) },
                ::open,
            ) {
                library = false
                showActions = true
            }
        }
        return
    }
    val activities = remember(records) { records.filterNot { it.imported } }
    val files =
        remember(records, search) {
            records.filter { it.imported && it.activity.contains(search, true) }
        }
    Column(Modifier.fillMaxSize().background(Mist).systemBarsPadding()) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 7.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            RecTool(Icons.Default.ChevronLeft, tr("返回", "Back")) { back() }
            Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                Text(
                    if (fullList) tr("本地徒步记录", "Local activities") else tr("徒步记录", "Activity log"),
                    fontWeight = FontWeight.Bold,
                    fontSize = 18.sp,
                )
            }
            RecTool(
                if (library) Icons.Default.Add else Icons.Outlined.Folder,
                tr("导入线路", "Import route"),
            ) {
                if (library) loadFile.launch(arrayOf("*/*"))
                else {
                    fullList = false
                    library = true
                }
            }
        }
        if (!fullList)
            Row(
                Modifier.padding(horizontal = 18.dp, vertical = 10.dp)
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(10.dp))
                    .background(Color(0xffe4e4e8))
                    .padding(2.dp)
            ) {
                listOf(tr("我的活动", "Activities"), tr("我的线路", "Routes")).forEachIndexed { index, title
                    ->
                    val selected = library == (index == 1)
                    Box(
                        Modifier.weight(1f)
                            .clip(RoundedCornerShape(8.dp))
                            .background(if (selected) Color.White else Color.Transparent)
                            .clickable { library = index == 1 }
                            .padding(vertical = 6.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(
                            title,
                            fontSize = 14.sp,
                            fontWeight = if (selected) FontWeight.Bold else FontWeight.Normal,
                        )
                    }
                }
            }
        if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        if (message.isNotEmpty()) Text(message, Modifier.padding(16.dp), color = RedStop)
        LazyColumn(
            Modifier.fillMaxSize(),
            contentPadding = PaddingValues(18.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            if (!fullList && !library) {
                item {
                    Row(
                        Modifier.fillMaxWidth()
                            .clip(RoundedCornerShape(17.dp))
                            .background(Color.White)
                            .clickable { onRecord(emptyList()) }
                            .padding(16.dp),
                        horizontalArrangement = Arrangement.spacedBy(16.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Box(
                            Modifier.size(48.dp).background(Leaf, CircleShape),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(Icons.Default.Hiking, null, Modifier.size(30.dp))
                        }
                        Column(Modifier.weight(1f)) {
                            Text(
                                if (draft == null) tr("进入记录地图", "Open recorder")
                                else tr("返回当前活动", "Return to activity"),
                                fontWeight = FontWeight.Bold,
                                fontSize = 17.sp,
                            )
                            Text(tr("离线可用", "Works offline"), fontSize = 14.sp, color = Muted)
                        }
                        Icon(Icons.Default.ChevronRight, null, tint = Color.LightGray)
                    }
                }
                item {
                    HistoryCard {
                        RecRow(Icons.Default.History, tr("全部活动", "All activities")) {
                            fullList = true
                        }
                        if (owner.isNotEmpty() && onPlans != null)
                            RecRow(
                                Icons.Outlined.CalendarMonth,
                                tr("我的计划", "My plans"),
                                onClick = onPlans,
                            )
                        if (onCloud != null)
                            RecRow(
                                Icons.Outlined.Cloud,
                                tr("徒步云同步", "Cloud sync"),
                                onClick = onCloud,
                            )
                        RecRow(Icons.Outlined.PanTool, tr("定位与隐私", "Location & privacy")) {
                            privacy = true
                        }
                    }
                }
                if (activities.isNotEmpty()) {
                    item { Text(tr("上次活动", "Last activity"), color = Muted, fontSize = 14.sp) }
                    item { HistoryItem(activities.first()) { open(activities.first()) } }
                }
            } else {
                if (library) {
                    item {
                        HistoryCard {
                            RecRow(
                                Icons.Default.FileOpen,
                                tr("导入线路", "Import route"),
                                "GPX · KML · KMZ",
                            ) {
                                loadFile.launch(arrayOf("*/*"))
                            }
                            RecRow(
                                Icons.Outlined.DownloadForOffline,
                                tr("已下载线路", "Downloaded routes"),
                            ) {
                                offline = true
                            }
                        }
                    }
                    item {
                        OutlinedTextField(
                            search,
                            { search = it },
                            Modifier.fillMaxWidth(),
                            shape = CircleShape,
                            singleLine = true,
                            leadingIcon = { Icon(Icons.Default.Search, null) },
                            placeholder = { Text(tr("搜索线路", "Search routes")) },
                        )
                    }
                }
                val shown = if (library) files else activities
                if (shown.isEmpty() && !busy)
                    item {
                        Column(
                            Modifier.fillMaxWidth().padding(vertical = 56.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.spacedBy(9.dp),
                        ) {
                            Icon(
                                if (library) Icons.Outlined.Map else Icons.Default.Hiking,
                                null,
                                Modifier.size(50.dp),
                                tint = Muted,
                            )
                            Text(
                                if (library) tr("暂无线路", "No routes")
                                else tr("暂无徒步记录", "No activities yet"),
                                fontSize = 20.sp,
                                fontWeight = FontWeight.Bold,
                            )
                            Text(
                                if (library)
                                    tr(
                                        "可从文件导入或从最近徒步生成。",
                                        "Import a file or save a recent activity as a route.",
                                    )
                                else tr("结束活动后，记录会保存在这台设备上。", "Finished hikes appear here."),
                                color = Muted,
                                fontSize = 14.sp,
                            )
                        }
                    }
                items(shown, key = { it.id }) { record -> HistoryItem(record) { open(record) } }
            }
        }
    }
    if (privacy)
        RecSheet(tr("定位与隐私", "Location & privacy"), { privacy = false }) {
            Text(
                tr(
                    "开始徒步后，锁屏或切换应用时仍会采集位置。暂停或结束后会停止轨迹采集。",
                    "While recording, location updates continue when your screen locks. Pause or finish to stop tracking.",
                )
            )
            Text(
                tr(
                    "轨迹默认保存在本机。备份到云端和公开线路需分别确认。导出 GPX 会包含位置、时间和沿途标记。",
                    "Tracks are stored locally by default. Backups and publication are separate decisions. GPX includes positions, times and markers.",
                )
            )
            RecRow(Icons.Outlined.Settings, tr("系统权限", "App permissions")) {
                context.startActivity(
                    Intent(
                        Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        Uri.parse("package:${context.packageName}"),
                    )
                )
            }
        }
}

@Composable
private fun HistoryCard(content: @Composable ColumnScope.() -> Unit) {
    Column(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(20.dp))
            .background(Color.White)
            .padding(horizontal = 14.dp, vertical = 7.dp),
        content = content,
    )
}

@Composable
private fun HistoryItem(hike: Hike, open: () -> Unit) {
    HistoryCard {
        Row(
            Modifier.fillMaxWidth().clickable(onClick = open).padding(vertical = 9.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(
                    hike.activity,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(dateText(hike.start), color = Muted, fontSize = 14.sp)
                Text("${hike.km} km · ${clockString(hike.activeMs)}", fontSize = 14.sp)
            }
            Icon(Icons.Default.ChevronRight, null, tint = Color.LightGray)
        }
    }
}

@Composable
internal fun ActivityDetails(
    original: Hike,
    close: () -> Unit,
    onRecord: (List<Pair<Double, Double>>) -> Unit,
    autoReplay: Boolean = false,
    autoSaveRoute: Boolean = false,
) {
    val context = LocalContext.current
    val store = remember { Store.get(context) }
    val scope = rememberCoroutineScope()
    var hike by remember(original.id) { mutableStateOf(original) }
    val points = hike.points
    val lines = remember(points) { points.lines() }
    val profile = remember(points) { Profile(points) }
    val markers = remember(hike.marks) { hike.marks.pins() }
    val stops = remember(hike.marks) { hike.marks.filterNot { it.albumEntry } }
    val photos = remember(hike.marks) { hike.albumPaths + stops.flatMap { it.photos } }
    val canReplay = profile.length > 0 && points.size >= 2
    var playing by
        rememberSaveable(original.id) {
            mutableStateOf(
                autoReplay && canReplay && android.animation.ValueAnimator.areAnimatorsEnabled()
            )
        }
    var map by remember { mutableStateOf(false) }
    var more by remember { mutableStateOf(false) }
    var editReview by remember { mutableStateOf(false) }
    var rename by remember { mutableStateOf(false) }
    var selected by remember { mutableStateOf<Mark?>(null) }
    var preview by remember { mutableStateOf<String?>(null) }
    var message by remember { mutableStateOf("") }
    var delete by remember { mutableStateOf(false) }
    var resumeImported by remember { mutableStateOf(false) }
    var saveRoute by
        rememberSaveable(original.id) {
            mutableStateOf(autoSaveRoute && canReplay && !hike.imported)
        }
    var busy by remember { mutableStateOf(false) }
    var stats by remember { mutableStateOf(false) }
    val review =
        remember(hike.review) { hike.review?.let { runCatching { JSONObject(it) }.getOrNull() } }

    fun persist(updated: Hike) {
        busy = true
        scope.launch {
            try {
                withContext(Dispatchers.IO) { store.updateDetails(updated) }
                hike = updated
            } catch (_: Exception) {
                message = tr("保存失败，请检查本机存储。", "Could not save changes.")
            } finally {
                busy = false
            }
        }
    }

    val export =
        rememberLauncherForActivityResult(CreateDocument("application/gpx+xml")) { uri ->
            if (uri != null)
                scope.launch {
                    busy = true
                    try {
                        withContext(Dispatchers.IO) {
                            context.contentResolver.openOutputStream(uri, "wt")!!.use {
                                TrackFiles.exportGpx(hike, it)
                            }
                        }
                        message = tr("GPX 已导出", "GPX exported")
                    } catch (_: Exception) {
                        message = tr("无法导出 GPX", "Could not export GPX")
                    } finally {
                        busy = false
                    }
                }
        }
    var editingAlbum by rememberSaveable(hike.id) { mutableStateOf(false) }
    if (editingAlbum) ActivityAlbum(hike, { hike = it }, { editingAlbum = false })

    BackHandler {
        when {
            playing -> playing = false
            map -> map = false
            else -> close()
        }
    }
    if (playing) {
        HikeReplay(hike) { playing = false }
        return
    }
    if (map) {
        Box(Modifier.fillMaxSize()) {
            TrailMap(
                Modifier.fillMaxSize(),
                lines = lines,
                pins = markers,
                onPin = { id -> selected = hike.marks.find { it.id == id } },
            )
            RecTool(
                Icons.Default.Close,
                tr("关闭地图", "Close map"),
                modifier = Modifier.statusBarsPadding().padding(16.dp),
            ) {
                map = false
            }
            RecPill(
                tr("沿此路线走", "Follow route"),
                Modifier.align(Alignment.BottomCenter)
                    .navigationBarsPadding()
                    .padding(25.dp)
                    .fillMaxWidth(),
                canReplay,
            ) {
                onRecord(SegmentedTrack(lines))
            }
        }
    } else
        Column(Modifier.fillMaxSize().background(Mist).systemBarsPadding()) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 15.dp, vertical = 7.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                RecTool(Icons.Default.ChevronLeft, tr("返回", "Back"), action = close)
                Text(
                    if (hike.imported) tr("线路详情", "Route details")
                    else tr("活动详情", "Activity details"),
                    fontSize = 18.sp,
                    fontWeight = FontWeight.Bold,
                )
                RecTool(Icons.Default.MoreHoriz, tr("活动操作", "Activity options")) { more = true }
            }
            if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
            if (message.isNotEmpty())
                Text(message, Modifier.padding(horizontal = 20.dp, vertical = 7.dp), color = Pine)
            LazyColumn(
                Modifier.fillMaxSize(),
                verticalArrangement = Arrangement.spacedBy(14.dp),
                contentPadding = PaddingValues(15.dp),
            ) {
                item {
                    HistoryCard {
                        Text(
                            hike.activity,
                            Modifier.padding(top = 8.dp),
                            fontWeight = FontWeight.Bold,
                            fontSize = 27.sp,
                        )
                        Text(
                            dateText(hike.start),
                            Modifier.padding(vertical = 5.dp),
                            color = Muted,
                            fontSize = 14.sp,
                        )
                        Box(
                            Modifier.fillMaxWidth().height(172.dp).clip(RoundedCornerShape(15.dp))
                        ) {
                            TrailMap(
                                Modifier.fillMaxSize(),
                                lines = lines,
                                pins = markers,
                                onPin = { id -> selected = hike.marks.find { it.id == id } },
                                onTap = { map = true },
                            )
                            RecTool(
                                Icons.Default.OpenInFull,
                                tr("查看活动轨迹", "Open map"),
                                modifier = Modifier.align(Alignment.TopEnd).padding(8.dp),
                                size = 36,
                            ) {
                                map = true
                            }
                            if (canReplay)
                                RecTool(
                                    Icons.Default.PlayArrow,
                                    tr("重播", "Replay"),
                                    modifier = Modifier.align(Alignment.BottomEnd).padding(8.dp),
                                    size = 40,
                                ) {
                                    playing = true
                                }
                        }
                        Row(Modifier.fillMaxWidth().padding(vertical = 15.dp)) {
                            Metric(hike.km, tr("里程 · km", "Distance · km"), Modifier.weight(1f), 21)
                            Metric(
                                clockString(hike.activeMs),
                                tr("耗时", "Duration"),
                                Modifier.weight(1.15f),
                                19,
                            )
                            Metric(
                                if (hike.totals.hasElevation)
                                    hike.totals.ascent.roundToInt().toString()
                                else "—",
                                tr("爬升 · m", "Ascent · m"),
                                Modifier.weight(1f),
                                21,
                            )
                        }
                        if (canReplay)
                            RecPill(
                                if (hike.imported) tr("沿此路线走", "Follow route")
                                else tr("再走一次", "Hike again"),
                                Modifier.fillMaxWidth(),
                            ) {
                                onRecord(SegmentedTrack(lines))
                            }
                        RecRow(
                            Icons.AutoMirrored.Filled.ShowChart,
                            tr("更多活动数据", "More statistics"),
                        ) {
                            stats = true
                        }
                    }
                }
                if (profile.samples.isNotEmpty())
                    item {
                        HistoryCard {
                            Text(
                                tr("海拔变化", "Elevation"),
                                Modifier.padding(vertical = 10.dp),
                                fontWeight = FontWeight.Bold,
                                fontSize = 18.sp,
                            )
                            AltitudeChart(profile)
                        }
                    }
                if (photos.isNotEmpty())
                    item {
                        HistoryCard {
                            Text(
                                tr("活动相册", "Photos") + " · " + photos.size,
                                Modifier.padding(vertical = 8.dp),
                                fontWeight = FontWeight.Bold,
                            )
                            LazyRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                                items(photos) { path ->
                                    AsyncImage(
                                        File(path),
                                        null,
                                        Modifier.size(76.dp)
                                            .clip(RoundedCornerShape(12.dp))
                                            .clickable { preview = path },
                                        contentScale = ContentScale.Crop,
                                    )
                                }
                            }
                        }
                    }
                if (stops.isNotEmpty())
                    item {
                        HistoryCard {
                            Text(
                                tr("沿途标记", "Markers") + " · " + stops.size,
                                Modifier.padding(vertical = 8.dp),
                                fontWeight = FontWeight.Bold,
                                fontSize = 18.sp,
                            )
                            stops.forEach { marker ->
                                RecRow(
                                    Icons.Outlined.Flag,
                                    marker.title,
                                    if (marker.time > 0) dateText(marker.time) else "",
                                ) {
                                    selected = marker
                                }
                            }
                        }
                    }
                if (!hike.imported)
                    item {
                        HistoryCard {
                            if (review != null) {
                                Text(
                                    "★".repeat(review.optInt("rating").coerceIn(0, 5)),
                                    fontSize = 20.sp,
                                    color = Color(0xffff9800),
                                )
                                Text(review.optString("notes"))
                            }
                            RecRow(
                                Icons.Outlined.RateReview,
                                if (review == null) tr("添加评价", "Add review")
                                else tr("编辑评价", "Edit review"),
                            ) {
                                editReview = true
                            }
                            RecRow(
                                Icons.Outlined.AddPhotoAlternate,
                                tr("编辑活动相册", "Edit activity photos"),
                            ) {
                                if (!busy) editingAlbum = true
                            }
                            CloudActions(hike)
                        }
                    }
                item {
                    HistoryCard {
                        RecRow(Icons.Default.IosShare, tr("导出 GPX", "Export GPX")) {
                            export.launch("OnTrail-${hike.id}.gpx")
                        }
                        if (hike.imported && canReplay)
                            RecRow(
                                Icons.Default.Hiking,
                                tr("从这条轨迹继续记录", "Continue recording from this route"),
                            ) {
                                resumeImported = true
                            }
                        if (!hike.imported && canReplay)
                            RecRow(Icons.Outlined.Map, tr("保存到我的线路", "Save as route")) {
                                saveRoute = true
                            }
                    }
                }
            }
        }
    selected?.let { MarkDetail(it, { selected = null }) }
    preview?.let { PhotoViewer(it) { preview = null } }
    if (more)
        RecSheet(tr("活动操作", "Activity options"), { more = false }) {
            if (canReplay)
                RecRow(Icons.Default.Replay, tr("重播", "Replay")) {
                    more = false
                    playing = true
                }
            if (hike.imported)
                RecRow(Icons.Outlined.Edit, tr("重命名", "Rename")) {
                    more = false
                    rename = true
                }
            if (!hike.imported) {
                RecRow(Icons.Outlined.AddPhotoAlternate, tr("编辑活动相册", "Edit activity photos")) {
                    more = false
                    if (!busy) editingAlbum = true
                }
                RecRow(Icons.Outlined.RateReview, tr("编辑评价", "Review")) {
                    more = false
                    editReview = true
                }
            }
            RecRow(Icons.Default.IosShare, tr("导出 GPX", "Export GPX")) {
                more = false
                export.launch("OnTrail-${hike.id}.gpx")
            }
            RecRow(Icons.Outlined.Share, tr("分享数据", "Share stats")) {
                more = false
                val intent =
                    Intent(Intent.ACTION_SEND)
                        .setType("text/plain")
                        .putExtra(
                            Intent.EXTRA_TEXT,
                            "${hike.activity} · ${hike.km} km · ${clockString(hike.activeMs)} · ↗ ${hike.totals.ascent.roundToInt()} m",
                        )
                context.startActivity(Intent.createChooser(intent, tr("分享数据", "Share stats")))
            }
            RecRow(Icons.Outlined.Delete, tr("删除本地记录", "Delete local copy"), color = RedStop) {
                more = false
                delete = true
            }
        }
    if (stats)
        RecSheet(tr("更多活动数据", "More statistics"), { stats = false }) {
            val totals = hike.totals
            val pace =
                if (totals.meters <= 0) "—"
                else clockString((hike.activeMs * 1000 / totals.meters).toLong())
            val entries =
                listOf(
                    tr("总耗时", "Elapsed") to clockString(hike.elapsedMs),
                    tr("活动时长", "Active") to clockString(hike.activeMs),
                    tr("移动时间", "Moving") to clockString((totals.moving * 1000).toLong()),
                    tr("平均配速", "Average pace") to "$pace /km",
                    tr("累计下降", "Descent") to
                        if (totals.hasElevation) "${totals.descent.roundToInt()} m" else "—",
                    tr("最高海拔", "Highest elevation") to
                        if (totals.hasElevation) "${profile.maxZ.roundToInt()} m" else "—",
                    tr("轨迹段", "Segments") to lines.size.toString(),
                    tr("定位点", "Samples") to points.size.toString(),
                )
            var summary by remember { mutableStateOf<Pair<Int, Int>?>(null) }
            LaunchedEffect(hike.id) {
                summary =
                    withContext(Dispatchers.IO) { RecordingDiagnostics.summary(context, hike.id) }
            }
            summary?.let {
                Text(tr("采样点 / 保留点", "Samples / accepted") + "   ${it.first} / ${it.second}")
                TextButton(
                    onClick = {
                        RecordingDiagnostics.clear(context, hike.id)
                        summary = null
                    }
                ) {
                    Text(tr("清除定位诊断", "Delete diagnostics"))
                }
            }
            entries.forEach { (label, value) ->
                Row(Modifier.fillMaxWidth().padding(vertical = 5.dp)) {
                    Text(label, Modifier.weight(1f))
                    Text(value, fontWeight = FontWeight.Bold)
                }
            }
        }
    if (resumeImported)
        AlertDialog(
            onDismissRequest = { resumeImported = false },
            title = { Text(tr("从这条轨迹继续记录", "Continue this track")) },
            text = {
                Text(
                    tr(
                        "保留历史路径和航点，继续记录时开启新轨迹段。若备份活动，也会备份这些历史数据。",
                        "Keep earlier paths and markers. New fixes will be recorded in a new segment. Backups include the earlier data.",
                    )
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        resumeImported = false
                        Recorder.loadImported(context, hike) { ok ->
                            if (ok) onRecord(emptyList())
                            else
                                message =
                                    tr("无法创建记录，请先结束当前活动。", "Finish your current activity first.")
                        }
                    }
                ) {
                    Text(tr("创建并进入录制", "Create and open"))
                }
            },
            dismissButton = {
                TextButton(onClick = { resumeImported = false }) { Text(tr("取消", "Cancel")) }
            },
        )
    if (delete)
        AlertDialog(
            onDismissRequest = { delete = false },
            title = { Text(tr("删除本地记录？", "Delete local activity?")) },
            text = {
                Text(
                    tr(
                        "同时删除本机保存的轨迹和照片。不会删除已有的云备份。",
                        "This removes the local track and photos. Existing cloud backups are retained.",
                    )
                )
            },
            dismissButton = {
                TextButton(onClick = { delete = false }) { Text(tr("取消", "Cancel")) }
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        delete = false
                        scope.launch {
                            try {
                                withContext(Dispatchers.IO) { store.delete(hike.id, hike.owner) }
                                close()
                            } catch (_: Exception) {
                                message = tr("删除失败", "Could not delete")
                            }
                        }
                    }
                ) {
                    Text(tr("删除", "Delete"), color = RedStop)
                }
            },
        )
    if (rename || saveRoute) {
        var title by remember { mutableStateOf(hike.activity) }
        RecSheet(
            if (saveRoute) tr("保存到我的线路", "Save as route") else tr("重命名", "Rename"),
            {
                rename = false
                saveRoute = false
            },
        ) {
            OutlinedTextField(
                title,
                { title = it.take(100) },
                Modifier.fillMaxWidth(),
                singleLine = true,
            )
            if (saveRoute)
                Text(
                    tr(
                        "只保存轨迹和海拔到本机，不含时间、速度、照片、标记或笔记。",
                        "Only the route and elevation are saved. Times, speeds, photos, markers and notes are excluded.",
                    ),
                    color = Muted,
                )
            RecPill(tr("保存", "Save"), Modifier.fillMaxWidth(), title.isNotBlank()) {
                if (saveRoute) {
                    scope.launch {
                        try {
                            withContext(Dispatchers.IO) {
                                val time = System.currentTimeMillis()
                                val cleaned =
                                    points.map { p ->
                                        TrackPoint(
                                            p.segment,
                                            Fix(
                                                p.fix.lat,
                                                p.fix.lon,
                                                0,
                                                -1.0,
                                                p.fix.height,
                                                p.fix.verticalAccuracy,
                                            ),
                                            "imported",
                                        )
                                    }
                                store.save(
                                    Hike(
                                        owner = hike.owner,
                                        activity = title.trim(),
                                        start = time,
                                        end = time,
                                        imported = true,
                                        points = cleaned,
                                        totals = hike.totals.copy(moving = 0.0),
                                    )
                                )
                            }
                            message = tr("已保存到我的线路", "Saved to routes")
                        } catch (_: Exception) {
                            message = tr("保存失败", "Unable to save")
                        }
                    }
                } else {
                    persist(hike.copy(activity = title.trim()))
                }
                rename = false
                saveRoute = false
            }
        }
    }
    if (editReview)
        ReviewEditor(review, { editReview = false }) { updated ->
            persist(hike.copy(review = updated.toString()))
            editReview = false
        }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ReviewEditor(initial: JSONObject?, close: () -> Unit, save: (JSONObject) -> Unit) {
    fun tags(key: String): Set<String> {
        val items = initial?.optJSONArray(key) ?: return emptySet()
        return List(items.length()) { items.getString(it) }.toSet()
    }
    var rating by remember { mutableIntStateOf(initial?.optInt("rating") ?: 0) }
    var notes by remember { mutableStateOf(initial?.optString("notes").orEmpty()) }
    var reasons by remember { mutableStateOf(tags("reasons")) }
    var conditions by remember { mutableStateOf(tags("conditions")) }
    var access by remember { mutableStateOf(tags("access")) }
    var difficulty by remember { mutableStateOf(initial?.optString("difficulty").orEmpty()) }
    var cost by remember { mutableStateOf(initial?.optString("parking_cost").orEmpty()) }
    var parking by remember { mutableStateOf(initial?.optString("parking_size").orEmpty()) }
    fun toggle(source: Set<String>, value: String) =
        if (value in source) source - value else source + value
    @Composable
    fun choices(
        title: String,
        options: List<String>,
        selected: Set<String>,
        click: (String) -> Unit,
    ) {
        if (options.isEmpty()) return
        Text(title, fontWeight = FontWeight.Bold)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            options.forEach { text ->
                FilterChip(
                    selected = text in selected,
                    onClick = { click(text) },
                    label = { Text(text) },
                )
            }
        }
    }
    RecSheet(tr("活动评价", "Activity review"), close) {
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) {
            for (i in 1..5) IconButton(
                onClick = {
                    if (rating != i) reasons = emptySet()
                    rating = i
                }
            ) {
                Icon(
                    if (i <= rating) Icons.Default.Star else Icons.Outlined.StarOutline,
                    "$i/5",
                    Modifier.size(37.dp),
                    tint = Color(0xfffc9c04),
                )
            }
        }
        val options =
            when (rating) {
                1,
                2 -> listOf("步道封闭", "私人领地", "路况差", "指引错误", "无卫生间")
                3 -> listOf("拥挤", "停车难", "路况一般", "无卫生间")
                4,
                5 -> listOf("路况好", "风景好", "易停车", "人少", "有卫生间", "适合带狗")
                else -> emptyList()
            }
        choices(tr("体验", "Experience"), options, reasons) { reasons = toggle(reasons, it) }
        choices(tr("难度", "Difficulty"), listOf("简单", "中等", "困难", "高强度"), setOf(difficulty)) {
            difficulty = if (difficulty == it) "" else it
        }
        choices(
            tr("路况", "Conditions"),
            listOf(
                "昆虫多",
                "无昆虫",
                "干燥",
                "泥泞",
                "尘土",
                "冰面",
                "积雪",
                "杂草",
                "障碍",
                "空气差",
                "垃圾",
                "有毒植物",
                "野花",
                "维护良好",
            ),
            conditions,
        ) {
            conditions = toggle(conditions, it)
        }
        choices(tr("进入要求", "Access"), listOf("需许可证", "收入场费"), access) {
            access = toggle(access, it)
        }
        choices(tr("停车费用", "Parking cost"), listOf("免费", "收费"), setOf(cost)) {
            cost = if (cost == it) "" else it
        }
        choices(tr("停车规模", "Parking capacity"), listOf("小型", "中型", "大型"), setOf(parking)) {
            parking = if (parking == it) "" else it
        }
        OutlinedTextField(
            notes,
            { notes = it.take(1000) },
            Modifier.fillMaxWidth(),
            label = { Text(tr("徒步感受", "Notes")) },
            minLines = 3,
        )
        RecPill(tr("保存", "Save"), Modifier.fillMaxWidth(), rating in 1..5) {
            val obj = initial?.let { JSONObject(it.toString()) } ?: JSONObject()
            obj.put("rating", rating)
                .put("notes", notes.trim())
                .put("reasons", JSONArray(reasons.toList()))
                .put("difficulty", difficulty.takeIf(String::isNotBlank))
                .put("conditions", JSONArray(conditions.toList()))
                .put("access", JSONArray(access.toList()))
                .put("parking_cost", cost.takeIf(String::isNotBlank))
                .put("parking_size", parking.takeIf(String::isNotBlank))
            if (!obj.has("photo_attachment_ids")) obj.put("photo_attachment_ids", JSONArray())
            save(obj)
        }
    }
}
