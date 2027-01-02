package cn.zhaodk.hiking.recording

import android.Manifest
import android.annotation.SuppressLint
import android.content.Intent
import android.hardware.*
import android.location.*
import android.net.Uri
import android.os.*
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.*
import androidx.compose.animation.core.*
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.DirectionsWalk
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.layout
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.*
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import androidx.lifecycle.compose.LifecycleResumeEffect
import cn.zhaodk.hiking.BuildConfig
import cn.zhaodk.hiking.core.*
import cn.zhaodk.hiking.social.options
import cn.zhaodk.hiking.social.str
import cn.zhaodk.hiking.explore.*
import java.util.Locale
import kotlin.math.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.first
import org.osmdroid.views.MapView

@Composable
fun RecordingScreen(
    reference: List<Pair<Double, Double>>,
    onClose: () -> Unit,
    onTeam: () -> Unit = {},
    onChat: () -> Unit = {},
    planId: String? = null,
    onRoom: (String) -> Unit = { onChat() },
    mapEntry: MapRecordingEntry? = null,
) {
    val session by Api.session.collectAsState()
    val owner = session?.optString("user_id").orEmpty()
    val context = LocalContext.current
    val state by Recorder.state.collectAsState()
    LaunchedEffect(owner) { Recorder.prepare(context, owner) }
    RecordTheme {
        if (state.owner != owner) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                if (state.warning == null) CircularProgressIndicator()
                else
                    Column {
                        Text(state.warning.orEmpty())
                        TextButton(onClick = { Recorder.prepare(context, owner) }) {
                            Text(tr("重试", "Retry"))
                        }
                        TextButton(onClick = onClose) { Text(tr("返回", "Back")) }
                    }
            }
        } else
            key(owner) {
                RecordingContent(
                    owner, state, reference, onClose, onTeam, onChat, planId, onRoom, mapEntry,
                )
            }
    }
}

private enum class Panel {
    Settings,
    More,
    Type,
    Layers,
    Permissions,
    GPS,
    Search,
    Routes,
    Marks,
    Mark,
    Camera,
    Detail,
    Discard,
}

@Composable
private fun RecordingContent(
    owner: String,
    state: RecordingState,
    reference: List<Pair<Double, Double>>,
    onClose: () -> Unit,
    onTeam: () -> Unit,
    onChat: () -> Unit,
    planId: String?,
    onRoom: (String) -> Unit,
    mapEntry: MapRecordingEntry?,
) {
    val context = LocalContext.current
    val prefs = remember { context.getSharedPreferences("recording.preferences", 0) }
    val hike = state.hike
    val active = hike != null
    val paused = hike?.pauseReason != null
    val running = active && !paused
    var kind by remember { mutableStateOf(hike?.activity ?: prefs.getString("activity", "徒步")!!) }
    var route by remember(reference) { mutableStateOf(reference.asReference()) }
    var selectedInfo by remember(reference) { mutableStateOf(reference.referenceInfo()) }
    var proposedInfo by remember { mutableStateOf(ReferenceInfo()) }
    val info = hike?.referenceInfo ?: selectedInfo
    val effective = hike?.reference ?: route
    val raster = remember(info.versionId) { referenceRaster(context, info.versionId) }
    var useOffline by rememberSaveable(info.versionId) { mutableStateOf(raster != null) }
    var layer by rememberSaveable { mutableIntStateOf(prefs.getInt("layer", 0)) }
    var showTrack by rememberSaveable { mutableStateOf(true) }
    var showMarks by rememberSaveable { mutableStateOf(true) }
    var diagnostics by remember { mutableStateOf(false) }
    var screenOn by rememberSaveable { mutableStateOf(prefs.getBoolean("screenOn", false)) }
    var startWithChannel by rememberSaveable(owner) { mutableStateOf(false) }
    var level by rememberSaveable { mutableIntStateOf(1) }
    var wantImport by remember { mutableStateOf(false) }
    var previewRoute by remember { mutableStateOf<List<TrackPoint>?>(null) }
    var history by remember { mutableStateOf(false) }
    var routePicker by remember { mutableStateOf(false) }
    var mode by rememberSaveable { mutableStateOf<Panel?>(null) }
    var focus by remember { mutableStateOf<MapFocus?>(null) }
    var overview by remember { mutableIntStateOf(0) }
    var follow by rememberSaveable { mutableStateOf(!paused && effective.isEmpty()) }
    var heading by rememberSaveable { mutableStateOf(false) }
    var mapHost by remember { mutableStateOf<MapView?>(null) }
    var selectedMark by remember { mutableStateOf<Mark?>(null) }
    var tapped by remember { mutableStateOf<Pair<Double, Double>?>(null) }
    var resumed by remember { mutableStateOf(false) }
    var allow by remember {
        mutableStateOf(context.allowed(Manifest.permission.ACCESS_FINE_LOCATION))
    }
    var permissionDenied by rememberSaveable { mutableStateOf(false) }
    var atCheckpoint by rememberSaveable { mutableStateOf(true) }
    val view = LocalView.current
    LifecycleResumeEffect(Unit) {
        resumed = true
        allow = context.allowed(Manifest.permission.ACCESS_FINE_LOCATION)
        onPauseOrDispose { resumed = false }
    }
    DisposableEffect(view, screenOn, running, resumed) {
        val prior = view.keepScreenOn
        view.keepScreenOn = screenOn && running && resumed
        onDispose { view.keepScreenOn = prior }
    }
    val canPreview =
        allow || (resumed && context.allowed(Manifest.permission.ACCESS_COARSE_LOCATION))
    val preview = previewFix(!active && canPreview && resumed)
    val current = if (active) state.current else preview
    val tracking = when {
        !follow || !canPreview -> RecordingTracking.Free
        heading -> RecordingTracking.Heading
        else -> RecordingTracking.North
    }
    val compass = if (tracking != RecordingTracking.Free && resumed) headingSensor() else null
    val bearing = tracking.bearing(compass, current, System.currentTimeMillis())
    RecordingCamera(mapHost, tracking, current, bearing)
    LaunchedEffect(running, hike?.id) {
        if (running) {
            follow = true
            heading = false
        }
    }
    LaunchedEffect(current != null, layer, follow, mapHost) {
        val host = mapHost
        if (
            follow && current != null && host != null && layer != 1 && host.zoomLevelDouble < 12.0
        ) {
            host.controller.setZoom(16.0)
            host.controller.setCenter(host.displayPoint(current.lat, current.lon))
            host.publishCamera()
        }
    }
    val lines =
        remember(hike?.points, showTrack) {
            if (showTrack) hike?.points.orEmpty().lines() else emptyList()
        }
    val guide = remember(effective) { effective.lines() }
    val pins =
        remember(hike?.marks, showMarks, tapped) {
            if (showMarks)
                hike?.marks.orEmpty().pins() + listOfNotNull(tapped?.let { MapPin("target", it) })
            else emptyList()
        }
    val pan by rememberUpdatedState {
        follow = false
        heading = false
        focus = null
    }
    val endpoints = remember(guide) { recordingEndpoints(guide) }
    val overlay = remember(guide) {
        val largest = guide.maxByOrNull { it.size }.orEmpty()
        RecordingOverlay(routeArrows(largest)) { pan() }
    }
    val overlays = remember(overlay) { listOf(overlay) }
    fun closePanel() {
        mode = null
        tapped = null
    }
    fun selectRoute(points: List<TrackPoint>, details: ReferenceInfo = ReferenceInfo()) {
        route = points
        selectedInfo = details
        if (hike != null) Recorder.edit(hike.id, reference = points, referenceInfo = details)
        follow = running
        focus = null
        overview++
        history = false
        routePicker = false
        level = if (running) 0 else 1
        closePanel()
    }
    fun considerRoute(points: List<TrackPoint>, details: ReferenceInfo = ReferenceInfo()) {
        proposedInfo = details
        routePicker = false
        history = false
        closePanel()
        if (active && points.isNotEmpty()) previewRoute = points else selectRoute(points, details)
    }
    fun start() {
        closePanel()
        startWithChannel = !active && mapEntry?.owner == owner
        Recorder.begin(context, owner, kind, effective, planId, diagnostics, info)
        diagnostics = false
        follow = true
    }
    val request =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
            allow = context.allowed(Manifest.permission.ACCESS_FINE_LOCATION)
            permissionDenied = !allow
            if (allow) {
                prefs.edit().putBoolean("noticeSeen", true).apply()
                start()
            }
        }
    val locateOnly =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
            allow = context.allowed(Manifest.permission.ACCESS_FINE_LOCATION)
            if (!allow) {
                permissionDenied = true
                mode = Panel.GPS
            } else follow = true
        }
    fun requestStart() {
        if (!allow || !prefs.getBoolean("noticeSeen", false)) mode = Panel.Permissions else start()
    }
    fun appSettings() {
        context.startActivity(
            Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:${context.packageName}"),
            )
        )
    }
    fun screenToggle(value: Boolean) {
        screenOn = value
        prefs.edit().putBoolean("screenOn", value).apply()
    }

    LaunchedEffect(hike?.id, paused) {
        if (running) level = 0
        if (paused) {
            level = 1
            follow = false
        }
    }
    LaunchedEffect(reference) {
        if (mapEntry == null && hike != null && reference.isNotEmpty() && hike.reference != route)
            mode = Panel.Routes
    }

    BackHandler {
        when {
            mode != null -> closePanel()
            level == 2 -> level = 1
            else -> onClose()
        }
    }

    val saved = state.saved
    if (saved != null) {
        ActivityDetails(
            saved,
            {
                Recorder.clearSaved()
                onClose()
            },
            { path ->
                Recorder.clearSaved()
                selectRoute(path.asReference(), path.referenceInfo())
            },
            autoReplay = true,
        )
        return
    }

    if (routePicker) {
        BackHandler { routePicker = false }
        SavedRoutes(
            onRecord = { considerRoute(it.asReference(), it.referenceInfo()) },
            onBack = { routePicker = false },
        )
        return
    }
    if (history) {
        HistoryScreen(
            {
                history = false
                wantImport = false
            },
            {
                wantImport = false
                considerRoute(it.asReference(), it.referenceInfo())
            },
            onPlans = onTeam,
            importOnOpen = wantImport,
        )
        return
    }

    previewRoute?.let { draft ->
        RouteConfirmation(draft, effective.isNotEmpty(), { previewRoute = null }) {
            previewRoute = null
            selectRoute(it, if (it === draft) proposedInfo else proposedInfo.reverse())
        }
        return
    }
    val warning = state.warning
    val altitude = remember(hike?.points) { Profile(hike?.points.orEmpty()) }
    val interrupted = hike?.pauseReason == "上次记录意外中断"
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(running, resumed) {
        while (running && resumed) {
            now = System.currentTimeMillis()
            delay(1000)
        }
    }
    val elapsed =
        (hike?.activeMs ?: 0L) +
            if (running) (now - (hike?.checkpoint ?: now)).coerceAtLeast(0) else 0L
    val stale = current == null || now - current.time !in -2000L..12000L || current.accuracy !in 0.0..30.0
    val weakGPS = current == null || current.accuracy !in 0.0..50.0 || now - current.time > 30_000
    val live = rememberRecordingChannel(hike, mapEntry?.takeIf { startWithChannel })
    LaunchedEffect(hike?.id) { if (hike != null) startWithChannel = false }
    var retryChat by remember { mutableIntStateOf(0) }
    val quick = key(retryChat) {
        cn.zhaodk.hiking.social.rememberQuickChat(live.current?.id?.takeIf { running && resumed })
    }
    val destination = quick.room?.str("destination_id")?.ifBlank { null }
        ?: quick.room?.optJSONObject("team")?.str("destination_id")?.ifBlank { null }
        ?: live.current?.destination
    val boundary = recordingBoundary(
        destination.takeIf { running }, quick.room?.optInt("boundary_revision"), owner,
    )
    var viewport by remember { mutableStateOf<MapViewport?>(null) }
    val nearby = rememberNearbyTeams(
        enabled = running && !live.disabled && live.showNearby,
        viewport = viewport,
        location = current?.takeIf {
            it.accuracy in 0.0..100.0 && now - it.time in -2000L..30000L
        }?.pair(),
        currentPlanId = live.current?.plan,
    ) { plan, room ->
        live.select(RecordRoom(room, tr("队伍", "Team"), plan))
    }
    if (running && resumed) {
        RecordingChannels(live, hike, current, quick, now, onTeam, onRoom, onChat, nearby.status) { pin ->
            follow = false
            focus = MapFocus(pin.point, 17.0)
            level = 0
        }
    }
    val composing = running && live.editor && live.current != null
    val offCourse = running && !stale && state.routeStatus.startsWith("已偏离")
    LaunchedEffect(overlay, mapHost, current, state.offCourseTarget, offCourse) {
        overlay.from = current?.takeIf { offCourse }?.let { org.osmdroid.util.GeoPoint(it.lat, it.lon) }
        overlay.target = state.offCourseTarget?.takeIf { offCourse }?.let {
            org.osmdroid.util.GeoPoint(it.first, it.second)
        }
        mapHost?.invalidate()
    }
    val readOnlyRoom = running && quick.room?.let { "text" !in it.options("capabilities") } == true
    val showInput = composing || readOnlyRoom
    BoxWithConstraints(Modifier.fillMaxSize().background(Mist)) {
        val h = maxHeight
        val wide = maxWidth >= 340.dp
        val visualLayer = if (useOffline) 2 else layer
        val material = rememberMapGlass(mapHost, visualLayer, active)
        val glass = material.card
        val density = LocalDensity.current
        val navInset = with(density) { WindowInsets.navigationBars.getBottom(this).toDp() }
        val topInset = with(density) { WindowInsets.statusBars.getTop(this).toDp() }
        val regularBottom = if (navInset > 32.dp) navInset + 5.dp else 8.dp
        val miniBottom = maxOf(30.dp, navInset + 5.dp)
        val bottom = if (level == 0) miniBottom else regularBottom
        val top = maxOf(topInset + 4.dp, minOf(66.dp, h * .075f))
        val normalHeight = maxOf(252.dp, h * .294f)
        val compact = maxOf(78.dp, h * .091f) + miniBottom
        val standard = minOf(
            h * .50f,
            (if (paused && interrupted) maxOf(normalHeight, 293.dp) else normalHeight) +
                if (warning != null) 38.dp else 0.dp,
        ) + regularBottom
        val large = h * .89f + regularBottom
        val stops = remember(compact, standard, large) {
            PanelStops(large.value, compact.value, (standard - compact).value)
        }
        val drawer = rememberDrawerMotion(stops, level) { level = it }
        val scroll = rememberScrollState()
        val nested = drawerScroll(drawer, scroll)
        LaunchedEffect(level) { if (level != 2) scroll.scrollTo(0) }
        val panelHeight = compact + stops.at(level).dp - bottom
        val liveHeight = remember(drawer, compact) { { compact + drawer.travel.dp } }
        // Moving the camera at gesture frequency shifts the track under the user's fingers.
        var viewportHeight by remember { mutableStateOf(panelHeight + bottom) }
        LaunchedEffect(panelHeight, bottom, drawer) {
            snapshotFlow { drawer.dragging || drawer.settling }.first { !it }
            delay(80)
            viewportHeight = panelHeight + bottom
        }
        LaunchedEffect(mapHost, viewportHeight, follow, composing) {
            val host = mapHost ?: return@LaunchedEffect
            val offset =
                with(density) {
                    -((minOf(viewportHeight, normalHeight + regularBottom)) / 2 - 18.dp).roundToPx()
                }
            if (host.mapCenterOffsetY != offset && !composing) {
                host.setMapCenterOffset(0, offset)
                if (follow && current != null)
                    host.controller.setCenter(host.displayPoint(current.lat, current.lon))
                host.publishCamera()
                host.invalidate()
            }
        }
        key(overview) {
            TrailMap(
                Modifier.fillMaxSize(),
                lines = lines,
                reference = guide,
                pins =
                    pins + endpoints +
                        live.pins + nearby.pins +
                        listOfNotNull(state.routeProgress?.marker?.takeIf { running && !stale }),
                location = current?.takeIf { canPreview && !interrupted }?.pair(),
                follow = follow && canPreview && !interrupted,
                recording = true,
                overlays = overlays,
                boundary = boundary,
                bearing = bearing,
                onWindow = { viewport = it },
                focus = focus,
                onMapReady = { mapHost = it },
                satellite = layer == 1 && !useOffline,
                hybrid = layer == 3 && !useOffline,
                offline = layer == 2 || useOffline,
                offlineFile = raster.takeIf { useOffline },
                attributionBottom = if (running) 18 else 60,
                attributionInset = {
                    val inset = liveHeight()
                    if (inset + 84.dp > h - topInset) h else inset
                },
                onPin = { id ->
                    if (!composing && mode == null && !live.places && !live.teams && nearby.select(id))
                        return@TrailMap
                    if (id.startsWith("live:")) {
                        if (live.current?.plan == null) live.places = true else live.teams = true
                    }
                    if (id.startsWith("guide:") || id == "start" || id == "end") mode = Panel.Routes
                    selectedMark = hike?.marks?.find { it.id == id }
                    if (selectedMark != null) mode = Panel.Detail
                },
                onTap = { point ->
                    if (composing) live.editor = false
                    else if (active && mode == Panel.Mark) tapped = point
                },
            )
        }
        if (level != 2) {
            Column(
                Modifier.fillMaxWidth().padding(top = top),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                if (paused)
                    Text(
                        tr("已暂停", "Paused"),
                        Modifier.fillMaxWidth().background(Color(0xffffd445)).padding(6.dp),
                        fontWeight = FontWeight.Bold,
                        fontSize = 14.sp,
                        textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                    )
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 14.dp),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.Top,
                ) {
                    RecordingCloseTool(glass, onClose)
                    if (BuildConfig.DEBUG && running && wide && !composing)
                        Row(
                            Modifier.clip(CircleShape)
                                .background(Frost.copy(.88f))
                                .border(.5.dp, Color.Black.copy(.12f), CircleShape)
                                .clickable {
                                    wantImport = true
                                    history = true
                                }
                                .height(44.dp)
                                .padding(horizontal = 12.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(5.dp),
                        ) {
                            Icon(Icons.Outlined.FileDownload, null, Modifier.size(19.dp))
                            Text(
                                tr("导入", "Import"),
                                fontSize = 14.sp,
                                fontWeight = FontWeight.SemiBold,
                            )
                        }
                    Spacer(Modifier.weight(1f))
                    if (running) {
                        RecordingChannelButton(live, team = false)
                        RecordingChannelButton(live, team = true)
                    }
                    if (active) {
                        RecTool(
                            if (weakGPS) Icons.Default.LocationOff else Icons.Default.MoreHoriz,
                            tr("更多地图工具", "Map tools"),
                            if (weakGPS) Color(0xffeb8a12) else Ink,
                        ) {
                            mode = Panel.Settings
                        }
                    } else
                        RecordingLayerPreview(material, if (useOffline) 2 else layer) {
                            mode = Panel.Layers
                        }
                }
                if (running && effective.isNotEmpty()) {
                    Box(Modifier.padding(horizontal = 14.dp, vertical = 4.dp)) {
                        RecordingGuidance(info, state.routeStatus, stale, state.routeProgress, glass) {
                            if (offCourse) {
                                pan()
                                level = 0
                                overview++
                            } else mode = Panel.Routes
                        }
                    }
                }
                if (level == 0 && warning != null)
                    Text(warning, Modifier.background(Frost).padding(8.dp), color = RedStop)
            }
            if (running)
                Column(
                    Modifier.align(Alignment.TopStart)
                        .padding(
                            start = 14.dp,
                            top = top + if (effective.isNotEmpty()) 135.dp else 72.dp,
                        )
                        .fillMaxWidth(.78f),
                    verticalArrangement = Arrangement.spacedBy(9.dp),
                ) {
                    if (!live.comments || quick.messages.isEmpty()) RecordingScale(mapHost)
                    if (live.sharing > 0)
                        Text(
                            if (live.current?.plan != null) tr("队内共享中 · 停止", "Sharing · Stop")
                            else if (live.avatar) tr("头像共享中 · 停止", "Sharing · Stop")
                            else tr("匿名统计中 · 停止", "Anonymous · Stop"),
                            Modifier.clip(CircleShape)
                                .background(Frost)
                                .clickable {
                                    live.sharing = 0
                                    live.status = ""
                                }
                                .padding(10.dp),
                            color = Pine,
                        )
                    if (live.delayed)
                        Text(
                            tr("位置更新延迟，记录继续", "Position delayed. Recording continues."),
                            Modifier.background(Frost).padding(6.dp),
                        )
                    val keyboard = with(density) { WindowInsets.ime.getBottom(this).toDp() }
                    val roomSpace = h - top - (if (effective.isNotEmpty()) 150.dp else 88.dp) -
                        (if (composing) keyboard + 76.dp else panelHeight + bottom + 140.dp)
                    if (live.comments && !offCourse && !live.teams && !live.places && mode == null &&
                        roomSpace >= (if (composing) 64.dp else 140.dp)
                    ) {
                        Box(Modifier.heightIn(max = roomSpace)) {
                            cn.zhaodk.hiking.explore.LiveComments(
                                quick, open = { live.current?.let { onRoom(it.id) } },
                            )
                        }
                    }
                }
            val toolRoom = h - top - panelHeight - bottom - (if (readOnlyRoom) 62.dp else 0.dp)
            val shortcuts = running && toolRoom > (if (effective.isNotEmpty()) 298.dp else 232.dp)
            if (!composing && toolRoom > 180.dp)
                Row(
                    Modifier.fillMaxWidth()
                        .align(Alignment.BottomCenter)
                        .graphicsLayer {
                            translationY = (panelHeight + bottom - liveHeight()).toPx()
                        }
                        .padding(start = 14.dp, end = 14.dp, bottom = panelHeight + bottom + (if (shortcuts) 40.dp else 10.dp) + (if (readOnlyRoom) 62.dp else 0.dp)),
                    verticalAlignment = Alignment.Bottom,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (running) {
                        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                            if (live.current != null)
                                RecordingChatShortcut(live, quick, onRoom)
                            if (shortcuts)
                                RecTool(Icons.Outlined.CameraAlt, tr("拍摄沿途照片", "Take a photo"), bg = glass.copy(.87f)) {
                                    mode = Panel.Camera
                                }
                        }
                        Spacer(Modifier.weight(1f))
                        Row(
                            Modifier.clip(CircleShape)
                                .background(glass.copy(.87f))
                                .border(.5.dp, Color.Black.copy(.12f), CircleShape)
                                .clickable { mode = Panel.Routes }
                                .padding(horizontal = 12.dp)
                                .height(44.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(
                                Icons.Default.NearMe,
                                null,
                                tint = Pine,
                                modifier = Modifier.size(19.dp),
                            )
                            Text(
                                if (effective.isEmpty()) tr("导航", "Navigate")
                                else tr("跟线中", "Guide"),
                                Modifier.padding(horizontal = 7.dp),
                                fontSize = 15.sp,
                                fontWeight = FontWeight.SemiBold,
                            )
                            Icon(
                                Icons.Default.ChevronRight,
                                null,
                                tint = Muted,
                                modifier = Modifier.size(17.dp),
                            )
                        }
                    }
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        if (shortcuts)
                            RecTool(Icons.Outlined.AddLocationAlt, tr("添加路况标记", "Add a marker"), bg = glass.copy(.87f)) {
                                mode = Panel.Mark
                            }
                        TrackingButton(tracking, canPreview && !interrupted, glass.copy(.87f)) { next ->
                            when {
                                interrupted -> mode = Panel.GPS
                                !canPreview -> locateOnly.launch(
                                    arrayOf(
                                        Manifest.permission.ACCESS_COARSE_LOCATION,
                                        Manifest.permission.ACCESS_FINE_LOCATION,
                                    )
                                )
                                else -> {
                                    focus = null
                                    follow = next != RecordingTracking.Free
                                    heading = next == RecordingTracking.Heading
                                }
                            }
                        }
                    }
                    if (!running) {
                        Spacer(Modifier.weight(1f))
                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            RecTool(Icons.Default.Search, tr("搜索地点", "Search places"), bg = glass) {
                                mode = Panel.Search
                            }
                            RecTool(
                                Icons.Outlined.Info,
                                tr("位置详情", "Location details"),
                                bg = glass,
                            ) {
                                mode = Panel.GPS
                            }
                        }
                    }
                }
        }

        if (showInput) {
            Box(
                Modifier.align(Alignment.BottomCenter).imePadding()
                    .graphicsLayer {
                        if (!composing) translationY = (panelHeight + bottom - liveHeight()).toPx()
                    }
                    .padding(bottom = if (composing) 8.dp else panelHeight + bottom + 4.dp),
            ) {
                RecordingChatInput(live, quick, onRoom) { retryChat++ }
            }
        }
        if (!composing)
            Surface(
                Modifier.align(Alignment.BottomCenter)
                    // This floating sheet has a pinned footer. Resize only its viewport,
                    // keeping both map measurement and camera updates outside the gesture.
                    .layout { measurable, constraints ->
                        val p = (drawer.travel / stops.preview.coerceAtLeast(1f)).coerceIn(0f, 1f)
                        val q = ((drawer.travel - stops.preview) /
                            (stops.list - stops.preview).coerceAtLeast(1f)).coerceIn(0f, 1f)
                        val gap = lerp(miniBottom, regularBottom, p)
                        val margin = (28f - 20f * p - 8f * q).dp.roundToPx()
                        val width = (constraints.maxWidth - 2 * margin).coerceIn(0, 590.dp.roundToPx())
                        val height = (liveHeight() - gap).roundToPx().coerceIn(0, constraints.maxHeight)
                        val card = measurable.measure(Constraints.fixed(width, height))
                        layout(constraints.maxWidth, constraints.maxHeight) {
                            card.placeRelative(
                                (constraints.maxWidth - width) / 2,
                                constraints.maxHeight - height - gap.roundToPx(),
                            )
                        }
                    }
                    .drawerTouch(drawer),
                shape = RoundedCornerShape(if (level != 2) 42.dp else 34.dp),
                color = when (level) {
                    2 -> Frost
                    0 -> glass.copy(alpha = .84f)
                    else -> glass
                },
                shadowElevation = if (level == 0) 5.dp else 11.dp,
                border = BorderStroke(0.5.dp, Color.Black.copy(0.21f)),
            ) {
                val mini by remember(drawer, stops) {
                    derivedStateOf { drawer.travel < minOf(stops.preview * .5f, 64f) }
                }
                Column(
                    modifier = if (level == 0) Modifier.drawerHandle(drawer, scroll) else Modifier,
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Box(
                        Modifier.fillMaxWidth()
                            .height(if (mini) 14.dp else 16.dp)
                            .then(if (level != 0) Modifier.drawerHandle(drawer, scroll) else Modifier)
                            .clickable { level = if (level == 2) 1 else level + 1 },
                        contentAlignment = Alignment.Center,
                    ) {
                        Box(
                            Modifier.width(57.dp)
                                .height(4.dp)
                                .clip(CircleShape)
                                .background(Color.Black.copy(.21f))
                        )
                    }
                    val expanded by remember(drawer, stops) {
                        derivedStateOf { drawer.travel > stops.preview + 32f }
                    }
                    if (mini && (level == 0 || !drawer.dragging)) {
                        Row(
                            Modifier.padding(horizontal = 14.dp).weight(1f).padding(bottom = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            HikeMetrics(
                                hike,
                                elapsed,
                                true,
                                Modifier.weight(1f).clickable { level = 1 },
                            )
                            if (!active)
                                RecPill(
                                    tr("开始", "Start"),
                                    Modifier.width(82.dp),
                                    !state.busy,
                                    ::requestStart,
                                )
                        }
                    } else {
                        Column(
                            Modifier.fillMaxWidth()
                                .weight(1f)
                                .padding(horizontal = 22.dp)
                                .nestedScroll(nested)
                                .verticalScroll(scroll, overscrollEffect = null),
                            verticalArrangement =
                                Arrangement.spacedBy(
                                    if (expanded) 16.dp else if (!active) 6.dp else 8.dp
                                ),
                            horizontalAlignment = Alignment.CenterHorizontally,
                        ) {
                            if (paused && (expanded || hike?.pauseReason != "徒步已暂停"))
                                Text(hike?.pauseReason.orEmpty(), fontWeight = FontWeight.Bold)
                            if (expanded && hike != null) {
                                Text(
                                    clockString(elapsed),
                                    fontSize = 22.sp,
                                    fontWeight = FontWeight.SemiBold,
                                )
                                Row(Modifier.fillMaxWidth()) {
                                    Metric(
                                        hike.km,
                                        tr("距离 · km", "Distance · km"),
                                        Modifier.weight(1f),
                                        44,
                                        weight = FontWeight.Medium,
                                    )
                                    Metric(
                                        if (hike.totals.hasElevation)
                                            hike.totals.ascent.roundToInt().toString()
                                        else "—",
                                        tr("爬升 · m", "Ascent · m"),
                                        Modifier.weight(1f),
                                        44,
                                        weight = FontWeight.Medium,
                                    )
                                }
                            } else
                                HikeMetrics(
                                    hike,
                                    elapsed,
                                    false,
                                    Modifier.fillMaxWidth().padding(top = 4.dp).clickable {
                                        level = if (level == 1) 2 else 1
                                    },
                                )
                            if (warning != null) {
                                Text(warning, color = RedStop, fontSize = 13.sp)
                                TextButton(
                                    onClick = {
                                        context.startActivity(
                                            Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS)
                                        )
                                    }
                                ) {
                                    Text(tr("打开定位设置", "Open location settings"))
                                }
                            }
                            if (active) {
                                if (interrupted)
                                    RecSwitch(
                                        tr("按上次记录时间结束", "End at last checkpoint"),
                                        atCheckpoint,
                                    ) {
                                        atCheckpoint = it
                                    }
                                if (paused && expanded && interrupted) {
                                    Text(
                                        tr(
                                            "继续将开启新轨迹段，暂停期间不计入运动时间。",
                                            "Resuming starts a new segment. Paused time is excluded.",
                                        ),
                                        color = Muted,
                                        fontSize = 13.sp,
                                    )
                                    Text(
                                        tr("查看轨迹", "View track"),
                                        Modifier.clip(CircleShape)
                                            .background(Mist)
                                            .clickable { level = 0 }
                                            .padding(horizontal = 14.dp, vertical = 6.dp),
                                        color = Pine,
                                        fontSize = 14.sp,
                                    )
                                }
                                if (!interrupted || expanded)
                                    AltitudeChart(altitude, compact = !expanded)
                                if (expanded) {
                                    ExtraMetrics(hike, current, altitude)
                                    if (state.diagnosing)
                                        TextButton(
                                            onClick = { Recorder.stopDiagnostics(context, hike.id) }
                                        ) {
                                            Text(tr("停止并清除本次定位诊断", "Stop and clear diagnostics"))
                                        }
                                    RecRow(
                                        Icons.Outlined.Map,
                                        tr("管理跟线", "Follow route"),
                                        if (effective.isEmpty()) tr("选择", "Choose")
                                        else tr("已选择", "Selected"),
                                    ) {
                                        mode = Panel.Routes
                                    }
                                    RecRow(Icons.Default.Route, tr("查看全线", "Show entire route")) {
                                        focus = null
                                        follow = false
                                        overview++
                                        level = 0
                                    }
                                    RecRow(
                                        Icons.Outlined.Flag,
                                        tr("沿途标记", "Markers"),
                                        hike.marks.size.toString(),
                                    ) {
                                        mode = Panel.Marks
                                    }
                                    RecSwitch(
                                        tr("记录时保持亮屏", "Keep screen awake"),
                                        screenOn,
                                        ::screenToggle,
                                    )
                                }
                            } else {
                                Column(verticalArrangement = Arrangement.spacedBy(1.dp)) {
                                    RecordingOption(
                                        Icons.Default.Hiking,
                                        tr("活动类型", "Activity"),
                                        kind,
                                    ) {
                                        mode = Panel.Type
                                    }
                                    RecordingOption(
                                        Icons.Outlined.Map,
                                        tr("参考线路", "Reference route"),
                                        if (route.isEmpty()) tr("选择", "Choose")
                                        else info.title ?: tr("已选择", "Selected"),
                                    ) {
                                        mode = Panel.Routes
                                    }
                                }
                                if (expanded) {
                                    RecRow(
                                        Icons.Outlined.Security,
                                        tr("记录权限", "Recording permissions"),
                                    ) {
                                        mode = Panel.Permissions
                                    }
                                    RecRow(
                                        Icons.Default.History,
                                        tr("本地徒步记录", "Local activities"),
                                    ) {
                                        history = true
                                    }
                                    RecSwitch(
                                        tr("记录时保持亮屏", "Keep screen awake"),
                                        screenOn,
                                        ::screenToggle,
                                    )
                                    RecSwitch(
                                        tr("本次定位诊断", "GPS diagnostics this time"),
                                        diagnostics,
                                    ) {
                                        diagnostics = it
                                    }
                                    if (diagnostics)
                                        Text(
                                            tr(
                                                "仅在本机短期保存原始位置、精度和过滤结果，最多 20 MiB。24 小时后安排清理，可随时清除。",
                                                "Store raw positions, accuracy and filter results locally, up to 20 MiB. Cleanup is scheduled after 24 hours.",
                                            ),
                                            fontSize = 13.sp,
                                            color = Muted,
                                        )
                                    RecRow(
                                        Icons.Default.KeyboardArrowDown,
                                        tr("收起记录页面", "Close recorder"),
                                    ) {
                                        onClose()
                                    }
                                }
                            }
                        }
                        if (hike == null) {
                            Box(
                                Modifier.fillMaxWidth()
                                    .background(Color.White.copy(.62f))
                                    .padding(horizontal = 17.dp, vertical = 6.dp)
                            ) {
                                RecPill(
                                    tr("开始", "Start"),
                                    Modifier.fillMaxWidth().height(46.dp),
                                    !state.busy,
                                    ::requestStart,
                                )
                            }
                        } else
                            Row(
                                Modifier.fillMaxWidth()
                                    .padding(horizontal = 16.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                RecTool(
                                    Icons.Default.MoreHoriz,
                                    tr("更多操作", "More options"),
                                    bg = Color(0xffe8e8e8),
                                ) {
                                    mode = Panel.More
                                }
                                Row(
                                    Modifier.weight(1f),
                                    horizontalArrangement =
                                        Arrangement.spacedBy(32.dp, Alignment.CenterHorizontally),
                                ) {
                                    if (paused) {
                                        RecTool(
                                            Icons.Default.PlayArrow,
                                            tr("继续记录", "Resume"),
                                            Color.White,
                                            Color(0xff009434),
                                            size = 64,
                                        ) {
                                            requestStart()
                                        }
                                        FinishButton {
                                            Recorder.finish(hike.id, interrupted && atCheckpoint)
                                        }
                                    } else
                                        RecTool(
                                            Icons.Default.Pause,
                                            tr("暂停记录", "Pause"),
                                            Color.White,
                                            Color(0xffff9500),
                                            size = 64,
                                        ) {
                                            Recorder.pause()
                                        }
                                }
                                Spacer(Modifier.width(44.dp))
                            }
                    }
                }
            }
    }

    when (mode) {
        null -> Unit
        Panel.Layers ->
            RecSheet(tr("地图图层", "Map layers"), ::closePanel) {
                var detail by remember { mutableStateOf(false) }
                Row(Modifier.align(Alignment.CenterHorizontally).background(Mist, CircleShape).padding(2.dp)) {
                    listOf(tr("图层", "Layers"), tr("细节", "Details")).forEachIndexed { index, title ->
                        Text(
                            title,
                            Modifier.clip(CircleShape)
                                .background(if (detail == (index == 1)) Color.White else Color.Transparent)
                                .clickable { detail = index == 1 }
                                .padding(horizontal = 22.dp, vertical = 6.dp),
                            fontSize = 14.sp, fontWeight = FontWeight.Medium,
                        )
                    }
                }
                if (detail) {
                    RecSwitch(tr("本次轨迹", "Show track"), showTrack) { showTrack = it }
                    RecSwitch(tr("显示标记", "Show markers"), showMarks) { showMarks = it }
                } else {
                    MapProviderChoice()
                    Text(tr("底图", "Base map"), fontWeight = FontWeight.SemiBold)
                    if (raster != null || context.rasterMap().exists() || layer == 2)
                        RecSwitch(tr("使用离线底图", "Use offline map"), useOffline || layer == 2) {
                            useOffline = it && raster != null
                            layer = if (it && !useOffline) 2 else 0
                            prefs.edit().putInt("layer", layer).apply()
                        }
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        listOf(
                            Triple(0, Icons.Outlined.Map, tr("标准", "Standard")),
                            Triple(3, Icons.Outlined.Layers, tr("混合", "Hybrid")),
                            Triple(1, Icons.Outlined.Public, tr("卫星", "Satellite")),
                        ).forEach { (value, icon, title) ->
                            val selected = !useOffline && layer == value
                            val shape = RoundedCornerShape(12.dp)
                            Column(
                                Modifier.weight(1f).clip(shape)
                                    .background(Pine.copy(if (selected) .19f else .06f))
                                    .border(1.dp, if (selected) Ink else Color.Transparent, shape)
                                    .clickable {
                                        useOffline = false
                                        layer = value
                                        prefs.edit().putInt("layer", layer).apply()
                                    }.padding(vertical = 14.dp),
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(9.dp),
                            ) {
                                Icon(icon, null)
                                Text(title, fontSize = 15.sp)
                            }
                        }
                    }
                    if (useOffline || layer == 2)
                        Text(tr("底图来自本地 MBTiles，覆盖范围外仍显示轨迹。",
                            "Using local MBTiles. Tracks remain visible outside coverage."), color = Muted)
                }
            }
        Panel.Type ->
            RecSheet(tr("选择活动类型", "Activity type"), ::closePanel) {
                var draft by remember { mutableStateOf(kind) }
                listOf("徒步", "步行").forEach { type ->
                    RecRow(
                        if (type == "徒步") Icons.Default.Hiking
                        else Icons.AutoMirrored.Filled.DirectionsWalk,
                        if (type == "徒步") tr(type, "Hiking") else tr(type, "Walking"),
                        checked = draft == type,
                    ) {
                        draft = type
                    }
                }
                RecPill(tr("保存", "Save"), Modifier.fillMaxWidth(), draft != kind) {
                    kind = draft
                    prefs.edit().putString("activity", kind).apply()
                    if (hike != null) Recorder.edit(hike.id, activity = kind)
                    closePanel()
                }
            }
        Panel.Routes ->
            RecSheet(tr("参考线路", "Reference route"), ::closePanel) {
                if (
                    mapEntry == null && hike != null && reference.isNotEmpty() && effective != reference.asReference()
                ) {
                    RecRow(Icons.Default.Route, tr("切换到刚选择的线路", "Use selected route")) {
                        considerRoute(reference.asReference(), reference.referenceInfo())
                    }
                }
                if (effective.isNotEmpty()) {
                    Text(
                        info.title ?: tr("参考线路", "Reference route"),
                        fontWeight = FontWeight.Bold,
                        fontSize = 17.sp,
                    )
                    Text(
                        if (info.reversed) tr("反向跟线", "Reverse direction")
                        else tr("按原方向跟线", "Original direction"),
                        color = Muted,
                    )
                    if (raster != null)
                        RecSwitch(tr("使用线路离线底图", "Use offline map"), useOffline) { useOffline = it }
                    RecRow(Icons.Default.ZoomOutMap, tr("查看全线", "View full route")) {
                        follow = false
                        focus = null
                        overview++
                        level = 0
                        closePanel()
                    }
                    RecRow(Icons.Default.SwapVert, tr("反向跟线", "Reverse route")) {
                        considerRoute(effective.reversed(), info.reverse())
                    }
                    RecRow(Icons.Default.Close, tr("停止跟线", "Stop following"), color = RedStop) {
                        selectRoute(emptyList())
                    }
                }
                RecRow(Icons.Default.History, tr("本地徒步记录", "Local activities")) {
                    closePanel()
                    history = true
                }
                RecRow(Icons.Outlined.Folder, tr("离线线路", "Offline routes")) {
                    closePanel()
                    routePicker = true
                }
            }
        Panel.Search ->
            SearchPlace(::closePanel) { position ->
                follow = false
                focus = MapFocus(position, 16.0)
                level = 0
                mode = null
                tapped = position
            }
        Panel.GPS ->
            RecSheet(tr("GPS 详情", "GPS details"), ::closePanel) {
                if (current != null) {
                    Text(
                        String.format(Locale.ROOT, "%.5f°, %.5f°", current.lat, current.lon),
                        fontWeight = FontWeight.Bold,
                        fontSize = 21.sp,
                    )
                    Text(tr("定位于 ", "Located at ") + dateText(current.time))
                    Text(tr("水平精度", "Accuracy") + " ±${current.accuracy.roundToInt()} m")
                    current.height?.let { Text(tr("海拔", "Elevation") + " ${it.roundToInt()} m") }
                } else Text(tr("尚未收到有效的定位点。", "No valid location yet."))
                if (!allow)
                    TextButton(onClick = ::appSettings) { Text(tr("前往定位设置", "Location settings")) }
                TextButton(
                    onClick = {
                        context.startActivity(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS))
                    }
                ) {
                    Text(tr("系统定位", "System location"))
                }
            }
        Panel.Permissions ->
            RecSheet(tr("记录权限", "Recording permissions"), ::closePanel) {
                Text(tr("后台定位", "Location while recording"), fontWeight = FontWeight.Bold)
                Text(
                    tr(
                        "请允许使用 App 期间精确定位，以便在锁屏或切换应用后继续记录轨迹。",
                        "Allow precise location while using the app so tracking continues with your screen locked.",
                    ),
                    color = Muted,
                )
                HorizontalDivider()
                Text(tr("锁屏实时活动", "Lock screen updates"), fontWeight = FontWeight.Bold)
                Text(
                    tr(
                        "锁屏时可查看耗时、里程和爬升。关闭通知也能记录轨迹。",
                        "See duration, distance and ascent on the lock screen. Recording also works without notifications.",
                    ),
                    color = Muted,
                )
                Text(
                    tr(
                        "暂停或结束记录后，停止为本次轨迹采集位置。",
                        "Location recording stops when you pause or finish.",
                    ),
                    fontSize = 14.sp,
                    color = Muted,
                )
                if (permissionDenied && !allow)
                    TextButton(onClick = ::appSettings) { Text(tr("去设置", "Settings")) }
                RecPill(
                    if (allow) tr("开始记录", "Start recording") else tr("允许定位", "Allow location"),
                    Modifier.fillMaxWidth(),
                ) {
                    val permissions = buildList {
                        if (!allow) {
                            add(Manifest.permission.ACCESS_COARSE_LOCATION)
                            add(Manifest.permission.ACCESS_FINE_LOCATION)
                        }
                        if (
                            Build.VERSION.SDK_INT >= 29 &&
                                !context.allowed(Manifest.permission.ACTIVITY_RECOGNITION)
                        )
                            add(Manifest.permission.ACTIVITY_RECOGNITION)
                        if (
                            Build.VERSION.SDK_INT >= 33 &&
                                !context.allowed(Manifest.permission.POST_NOTIFICATIONS)
                        )
                            add(Manifest.permission.POST_NOTIFICATIONS)
                    }
                    if (permissions.isEmpty()) {
                        prefs.edit().putBoolean("noticeSeen", true).apply()
                        start()
                    } else request.launch(permissions.toTypedArray())
                }
            }
        Panel.More,
        Panel.Settings ->
            RecSheet(tr("更多操作", "More options"), ::closePanel) {
                if (running)
                    RecRow(Icons.Outlined.People, tr("选择同行计划", "Choose a plan")) {
                        closePanel()
                        onTeam()
                    }
                RecRow(Icons.Outlined.CameraAlt, tr("拍摄沿途照片", "Take photo")) { mode = Panel.Camera }
                RecRow(Icons.Outlined.AddLocationAlt, tr("标记地点与路况", "Mark a location")) {
                    mode = Panel.Mark
                }
                if (!hike?.marks.isNullOrEmpty())
                    RecRow(
                        Icons.Outlined.Flag,
                        tr("沿途标记", "Markers"),
                        hike?.marks?.size.toString(),
                    ) {
                        mode = Panel.Marks
                    }
                RecRow(Icons.Default.Hiking, tr("更改活动类型", "Change activity")) { mode = Panel.Type }
                RecRow(Icons.Outlined.Map, tr("选择参考线路", "Choose reference route")) {
                    mode = Panel.Routes
                }
                RecRow(Icons.Outlined.Layers, tr("地图图层", "Map layers")) { mode = Panel.Layers }
                RecRow(Icons.Default.Search, tr("搜索地点", "Search places")) { mode = Panel.Search }
                RecRow(Icons.Default.MyLocation, tr("GPS 详情", "GPS details")) { mode = Panel.GPS }
                RecRow(Icons.Default.History, tr("本地徒步记录", "Local activities")) {
                    closePanel()
                    history = true
                }
                RecSwitch(tr("记录时保持亮屏", "Keep screen awake"), screenOn, ::screenToggle)
                RecRow(Icons.Default.KeyboardArrowDown, tr("收起记录页面", "Close recorder")) {
                    closePanel()
                    onClose()
                }
                if (paused && hike?.points?.all { it.reason == "imported" } == true)
                    RecRow(
                        Icons.Outlined.Delete,
                        tr("放弃本次记录", "Discard activity"),
                        color = RedStop,
                    ) {
                        mode = Panel.Discard
                    }
            }
        Panel.Mark,
        Panel.Camera ->
            if (hike != null) {
                MarkerComposer(hike, current, mode == Panel.Camera, ::closePanel)
            }
        Panel.Marks ->
            RecSheet(tr("沿途标记", "Markers"), ::closePanel) {
                if (hike?.marks.isNullOrEmpty()) Text(tr("暂无标记", "No markers"), color = Muted)
                hike?.marks?.forEach { mark ->
                    RecRow(Icons.Outlined.Flag, mark.title, detail = dateText(mark.time)) {
                        selectedMark = mark
                        mode = Panel.Detail
                    }
                }
            }
        Panel.Detail ->
            selectedMark?.let { mark ->
                MarkDetail(
                    mark,
                    ::closePanel,
                    update = { updated, done ->
                        if (hike == null) done(false)
                        else
                            Recorder.edit(hike.id, mark = updated) { ok ->
                                if (ok) selectedMark = updated
                                done(ok)
                            }
                    },
                    delete = {
                        if (hike != null)
                            Recorder.edit(hike.id, remove = mark.id) { if (it) closePanel() }
                    },
                )
            }
        Panel.Discard ->
            AlertDialog(
                onDismissRequest = ::closePanel,
                title = { Text(tr("放弃本次记录？", "Discard this activity?")) },
                text = {
                    Text(
                        tr(
                            "已记录的轨迹、标记和照片将一并删除。",
                            "The track, markers and attached photos will be deleted.",
                        )
                    )
                },
                confirmButton = {
                    TextButton(
                        onClick = {
                            if (hike != null) Recorder.finish(hike.id, discard = true)
                            closePanel()
                            level = 1
                        }
                    ) {
                        Text(tr("放弃记录", "Discard"), color = RedStop)
                    }
                },
                dismissButton = { TextButton(onClick = ::closePanel) { Text(tr("取消", "Cancel")) } },
            )
    }
}

@SuppressLint("MissingPermission")
@Composable
private fun previewFix(enabled: Boolean): Fix? {
    val context = LocalContext.current
    var last by remember(enabled) { mutableStateOf<Fix?>(null) }
    DisposableEffect(enabled) {
        var latestNanos = 0L
        val gps = context.getSystemService(LocationManager::class.java)
        val listener =
            object : LocationListener {
                override fun onLocationChanged(p: Location) {
                    // GNSS wall time can differ from Android wall time after an emulator
                    // snapshot or clock correction. Preview only; never append cached fixes.
                    val elapsed = p.elapsedRealtimeNanos
                    val age =
                        if (elapsed > 0)
                            (android.os.SystemClock.elapsedRealtimeNanos() - elapsed) / 1_000_000
                        else System.currentTimeMillis() - p.time
                    if (age !in -2000L..300_000L || elapsed < latestNanos) return
                    val estimate =
                        Fix(
                            p.latitude,
                            p.longitude,
                            System.currentTimeMillis() - age,
                            if (p.hasAccuracy()) p.accuracy.toDouble() else -1.0,
                            p.altitude.takeIf { p.hasAltitude() },
                            course = p.bearing.takeIf { p.hasBearing() }?.toDouble(),
                        )
                    if (!estimate.valid) return
                    latestNanos = elapsed
                    last = estimate
                }

                override fun onProviderEnabled(provider: String) = Unit

                override fun onProviderDisabled(provider: String) = Unit

                @Deprecated("Legacy provider")
                override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) = Unit
            }
        if (enabled)
            listOf("fused", LocationManager.NETWORK_PROVIDER, LocationManager.GPS_PROVIDER)
                .forEach { provider ->
                    runCatching {
                        if (gps.isProviderEnabled(provider)) {
                            runCatching { gps.getLastKnownLocation(provider) }
                                .getOrNull()
                                ?.let { listener.onLocationChanged(it) }
                            gps.requestLocationUpdates(
                                provider,
                                2000,
                                0f,
                                listener,
                                Looper.getMainLooper(),
                            )
                        }
                    }
                }
        onDispose { if (enabled) runCatching { gps.removeUpdates(listener) } }
    }
    LaunchedEffect(last?.time) {
        last?.let {
            delay((it.time + 300_000L - System.currentTimeMillis()).coerceIn(1L, 302_000L))
            if (last == it) last = null
        }
    }
    return last
}

@Composable
private fun HikeMetrics(hike: Hike?, elapsed: Long, compact: Boolean, modifier: Modifier) {
    val meters = hike?.totals?.meters ?: 0.0
    val climb =
        if (hike != null && !hike.totals.hasElevation) "—"
        else (hike?.totals?.ascent ?: 0.0).roundToInt().toString()
    Row(
        modifier,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        val timer =
            if (!compact && elapsed < 600_000L) clockString(elapsed).removePrefix("0")
            else clockString(elapsed)
        Metric(
            timer,
            tr("耗时", "Time"),
            Modifier.weight(if (timer.length > 5) 1.3f else 1f),
            if (timer.length > 5) 18 else 22,
            weight = if (compact || hike != null) FontWeight.Bold else FontWeight.Normal,
        )
        Metric(
            if (compact && meters < 1000) meters.roundToInt().toString() else hike?.km ?: "0.00",
            if (compact) tr("里程", "Distance")
            else if (hike == null) tr("距离 · km", "Distance · km")
            else tr("里程 · km", "Distance · km"),
            Modifier.weight(1f),
            if (compact) 22 else if (hike == null) 24 else 26,
            if (compact) if (meters < 1000) tr("米", "m") else tr("公里", "km") else "",
            weight = if (compact) FontWeight.Bold else FontWeight.Medium,
        )
        Metric(
            climb,
            if (compact) tr("爬升", "Ascent") else tr("爬升 · m", "Ascent · m"),
            Modifier.weight(1f),
            if (compact) 22 else 26,
            if (compact && climb != "—") tr("米", "m") else "",
            weight = if (compact) FontWeight.Bold else FontWeight.Medium,
        )
    }
}

@Composable
private fun ExtraMetrics(hike: Hike, current: Fix?, profile: Profile) {
    val speed = current?.speed?.takeIf { it >= 0 }
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row {
            Metric(
                profile.samples.lastOrNull()?.z?.roundToInt()?.toString() ?: "—",
                tr("海拔 · m", "Altitude · m"),
                Modifier.weight(1f),
                20,
            )
            Metric(
                profile.grade?.let { String.format(Locale.ROOT, "%+.1f", it) } ?: "—",
                tr("近期坡度 · %", "Grade · %"),
                Modifier.weight(1f),
                20,
            )
        }
        Row {
            Metric(
                speed?.takeIf { it >= 0.05 }?.let { clockString((1_000_000 / it).toLong()) } ?: "—",
                tr("配速 · /km", "Pace · /km"),
                Modifier.weight(1f),
                20,
            )
            Metric(
                speed?.let { String.format(Locale.ROOT, "%.1f", it * 3.6) } ?: "—",
                tr("速度 · km/h", "Speed · km/h"),
                Modifier.weight(1f),
                20,
            )
        }
        Row {
            Metric(
                if (hike.totals.hasElevation) "${hike.totals.descent.roundToInt()} m" else "—",
                tr("累计下降", "Descent"),
                Modifier.weight(1f),
                20,
            )
            Metric(current?.sunset() ?: "—", tr("预计日落", "Sunset"), Modifier.weight(1f), 20)
        }
    }
}

@Composable
private fun FinishButton(action: () -> Unit) {
    var holding by remember { mutableStateOf(false) }
    var hint by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf(false) }
    val click by rememberUpdatedState(action)
    val progress by
        animateFloatAsState(
            if (holding) 1f else 0f,
            animationSpec = tween(if (holding) 1200 else 0, easing = LinearEasing),
            label = "finishHold",
        )
    val label = tr("结束并保存记录", "Finish and save")
    val view = LocalView.current
    LaunchedEffect(hint) {
        if (hint) {
            delay(2000)
            hint = false
        }
    }
    LaunchedEffect(holding) {
        if (holding) {
            delay(1200)
            if (view.hasWindowFocus()) {
                view.performHapticFeedback(android.view.HapticFeedbackConstants.LONG_PRESS)
                click()
            }
            holding = false
        }
    }
    LifecycleResumeEffect(Unit) { onPauseOrDispose { holding = false } }
    Box(contentAlignment = Alignment.Center) {
        if (holding)
            CircularProgressIndicator(
                progress = { progress },
                modifier = Modifier.size(70.dp),
                color = RedStop,
            )
        Box(
            Modifier.size(64.dp)
                .background(RedStop, CircleShape)
                .semantics {
                    contentDescription = label
                    role = Role.Button
                    onClick {
                        confirm = true
                        true
                    }
                }
                .pointerInput(Unit) {
                    detectTapGestures(
                        onPress = {
                            holding = true
                            hint = false
                            val released = tryAwaitRelease()
                            if (holding && released) hint = true
                            holding = false
                        }
                    )
                },
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.Default.Stop, null, Modifier.size(35.dp), tint = Color.White)
        }
        if (hint)
            Text(
                tr("长按结束记录", "Hold to finish"),
                Modifier.offset(y = (-50).dp)
                    .wrapContentWidth(unbounded = true)
                    .background(Frost, CircleShape)
                    .padding(horizontal = 8.dp, vertical = 5.dp),
                fontSize = 13.sp,
                fontWeight = FontWeight.Bold,
                maxLines = 1,
            )
    }
    if (confirm)
        AlertDialog(
            onDismissRequest = { confirm = false },
            title = { Text(label) },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirm = false
                        click()
                    }
                ) {
                    Text(tr("保存", "Save"))
                }
            },
            dismissButton = {
                TextButton(onClick = { confirm = false }) { Text(tr("取消", "Cancel")) }
            },
        )
}

@Suppress("DEPRECATION")
@Composable
private fun SearchPlace(close: () -> Unit, focus: (Pair<Double, Double>) -> Unit) {
    val context = LocalContext.current
    var search by rememberSaveable { mutableStateOf("") }
    var results by remember { mutableStateOf(emptyList<Pair<String, Pair<Double, Double>>>()) }
    var completed by remember { mutableStateOf(false) }
    LaunchedEffect(search) {
        results = emptyList()
        completed = false
        if (search.isBlank()) return@LaunchedEffect
        delay(350)
        val q = search.trim()
        val nums = q.split(Regex("[,，\\s]+")).mapNotNull { it.toDoubleOrNull() }
        if (nums.size == 2 && nums[0] in -90.0..90.0 && nums[1] in -180.0..180.0) {
            results = listOf(q to (nums[0] to nums[1]))
        } else if (Geocoder.isPresent()) {
            results =
                withContext(Dispatchers.IO) {
                    runCatching {
                            Geocoder(context).getFromLocationName(q, 8).orEmpty().mapNotNull {
                                address ->
                                if (address.hasLatitude() && address.hasLongitude())
                                    (address.getAddressLine(0) ?: address.featureName ?: q) to
                                        (address.latitude to address.longitude)
                                else null
                            }
                        }
                        .getOrDefault(emptyList())
                }
        }
        completed = true
    }
    RecSheet(tr("搜索地点", "Search places"), close) {
        OutlinedTextField(
            search,
            { search = it },
            Modifier.fillMaxWidth(),
            label = { Text(tr("地点名称或纬度、经度", "Name or latitude, longitude")) },
            singleLine = true,
        )
        if (completed && results.isEmpty())
            Text(tr("没有找到地点，请尝试输入坐标。", "No results. Try coordinates."), color = Muted)
        results.forEach { (label, point) -> RecRow(Icons.Outlined.Place, label) { focus(point) } }
    }
}

@Composable
private fun headingSensor(): Float? {
    val context = LocalContext.current
    val manager = remember { context.getSystemService(SensorManager::class.java) }
    var heading by remember { mutableStateOf<Float?>(null) }
    DisposableEffect(manager) {
        val listener =
            object : SensorEventListener {
                val matrix = FloatArray(9)
                val angles = FloatArray(3)

                override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

                override fun onSensorChanged(event: SensorEvent) {
                    SensorManager.getRotationMatrixFromVector(matrix, event.values)
                    SensorManager.getOrientation(matrix, angles)
                    val azimuth = (Math.toDegrees(angles[0].toDouble()).toFloat() + 360f) % 360f
                    val delta = (azimuth - (heading ?: 0f) + 540f) % 360f - 180f
                    if (heading == null || abs(delta) > 3f) heading = azimuth
                }
            }
        manager.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)?.let { sensor ->
            manager.registerListener(listener, sensor, SensorManager.SENSOR_DELAY_UI)
        }
        onDispose { manager.unregisterListener(listener) }
    }
    return heading
}
