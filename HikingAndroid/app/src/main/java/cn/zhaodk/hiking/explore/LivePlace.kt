package cn.zhaodk.hiking.explore

import android.Manifest
import android.content.pm.PackageManager
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.*
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.pager.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import cn.zhaodk.hiking.recording.Recorder
import cn.zhaodk.hiking.recording.Store
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.lifecycle.*
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import cn.zhaodk.hiking.core.*
import cn.zhaodk.hiking.social.CHAT
import cn.zhaodk.hiking.social.ChatOutbox
import cn.zhaodk.hiking.social.PhotoReview
import cn.zhaodk.hiking.social.isChatCamera
import cn.zhaodk.hiking.social.rememberChatCamera
import cn.zhaodk.hiking.social.PositionAccumulator
import cn.zhaodk.hiking.social.QuickChat
import cn.zhaodk.hiking.social.instant
import cn.zhaodk.hiking.social.observe
import cn.zhaodk.hiking.social.options
import cn.zhaodk.hiking.social.publishPlaceLocation
import cn.zhaodk.hiking.social.rememberQuickChat
import coil.compose.AsyncImage
import java.time.Instant
import kotlinx.coroutines.*
import org.json.JSONObject

internal fun activeVisitors(rows: List<JSONObject>, now: Instant): List<JSONObject> =
    rows
        .filter { row ->
            row.text("session_id").isNotBlank() &&
                row.optJSONObject("center")?.coords() != null &&
                instant(row.text("expires_at"))?.isAfter(now) == true
        }
        .distinctBy { it.text("session_id") }

internal fun trailTint(index: Int) =
    listOf(0xffff9229, 0xff2fc750, 0xff0089ff, 0xff5956d6, 0xffff2d55, 0xff30b0c7)[index % 6]
        .toInt()

@Composable
private fun visitors(roomId: String?, owner: String?): List<JSONObject>? {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var latest by remember(roomId, owner) { mutableStateOf<List<JSONObject>?>(null) }
    LaunchedEffect(roomId, owner, lifecycle) {
        if (roomId == null || owner == null) return@LaunchedEffect
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            val buffer = PositionAccumulator(roomId, false)
            var points: List<JSONObject>? = null
            try {
                withContext(AccountScope(owner)) {
                    val session = this
                    launch {
                        observe(roomId, positionsOnly = true) { frame ->
                            buffer.frame(frame)?.let { points = it }
                            if (buffer.revoked) session.cancel()
                        }
                    }
                    launch {
                        while (isActive) {
                            try {
                                val snapshot = Api.get(CHAT + "rooms/$roomId/avatar-shares/")
                                buffer.snapshot(snapshot)?.let { points = it }
                            } catch (e: CancellationException) {
                                throw e
                            } catch (e: Exception) {
                                if (e is ApiError && e.status in setOf(401, 403, 404))
                                    session.cancel()
                            }
                            delay(30_000)
                        }
                    }
                    while (isActive) {
                        latest = points?.let { activeVisitors(it, Instant.now()) }
                        delay(1000)
                    }
                }
            } finally {
                latest = null
            }
        }
    }
    return latest
}

internal enum class LiveRouteVisibility {
    Waiting, Preview, Shown, Hidden;

    val visible get() = this == Shown || this == Preview
    fun receive(otherPeoplePresent: Boolean) = when (this) {
        Waiting, Preview -> if (otherPeoplePresent) Hidden else Shown
        else -> this
    }
    fun toggle() = if (visible) Hidden else Shown
}

private suspend fun RouteStore.fullReference(route: Route): SegmentedTrack {
    val metadata = this.route(route)
    check(metadata.matches(route) && !metadata.json.optBoolean("demo"))
    val lines = reference(metadata)
    check(lines.isNotEmpty() && lines.all { it.size >= 2 })
    return metadata.track(lines)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun LivePlace(
    group: Group,
    store: RouteStore,
    actions: TrailActions,
    initialTile: Int,
    onPlace: (Place) -> Unit,
    onRoute: (Route) -> Unit,
    showNearby: Boolean,
    changeNearby: (Boolean) -> Unit,
    close: () -> Unit,
) {
    val initial = group.place ?: return
    val owner = Api.userId?.takeUnless { Api.guest }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val keyboard = LocalFocusManager.current
    val appear = remember { Animatable(0f) }
    val haptic = LocalHapticFeedback.current
    LaunchedEffect(initial.id) {
        haptic.performHapticFeedback(androidx.compose.ui.hapticfeedback.HapticFeedbackType.TextHandleMove)
        appear.animateTo(1f, tween(340))
    }
    val size = LocalWindowInfo.current.containerSize
    val dp = LocalDensity.current.density
    var attributionHeight by remember { mutableIntStateOf(98) }
    var visitorHeight by remember { mutableIntStateOf(98) }
    var place by remember { mutableStateOf(initial) }
    var routes by remember { mutableStateOf(group.routes) }
    var active by remember { mutableStateOf(group.routes.singleOrNull()?.takeIf { initial.count == 1 }?.version) }
    var failed by remember { mutableStateOf(false) }
    var refresh by remember { mutableIntStateOf(0) }
    var more by remember { mutableStateOf(false) }
    var layers by remember { mutableStateOf(false) }
    var list by remember { mutableStateOf(false) }
    var tile by remember { mutableIntStateOf(initialTile) }
    var showPeople by remember { mutableStateOf(true) }
    var showComments by remember { mutableStateOf(true) }
    var visibility by remember { mutableStateOf(
        if (owner == null) LiveRouteVisibility.Shown else LiveRouteVisibility.Waiting
    ) }
    val showTrails = visibility.visible
    var composing by remember { mutableStateOf(false) }
    var sharePrompt by remember { mutableStateOf(false) }
    var duration by remember { mutableIntStateOf(0) }
    var sharing by remember { mutableIntStateOf(0) }
    var selectedPerson by remember { mutableStateOf<String?>(null) }
    var location by remember { mutableStateOf<LatLon?>(null) }
    var focus by remember { mutableStateOf<MapFocus?>(null) }
    var locating by remember { mutableStateOf(false) }
    var preparing by remember { mutableStateOf(false) }
    var waitingForShare by remember { mutableStateOf(false) }
    var viewport by remember { mutableStateOf<MapViewport?>(null) }
    var routeBusy by remember { mutableStateOf(false) }
    var reconnect by remember { mutableIntStateOf(0) }
    var connection by remember { mutableStateOf<String?>(null) }
    var room by remember(owner) { mutableStateOf(
        initial.json.text("room_id").takeIf { it.isNotBlank() && owner != null }) }
    var detailRetry by remember { mutableIntStateOf(0) }
    var detailFailed by remember { mutableStateOf(false) }
    var preparationFailure by remember { mutableStateOf(false) }
    var locationError by remember { mutableStateOf(false) }
    var boundary by remember { mutableStateOf<List<List<LatLon>>>(emptyList()) }
    var recenter by remember { mutableIntStateOf(0) }
    val nearby = rememberNearbyTeams(showNearby, viewport) { _, id -> actions.room?.invoke("teammap:$id") }
    val chat = key(reconnect) { rememberQuickChat(room) }
    val caps = chat.room?.options("capabilities").orEmpty()
    val snapshot = visitors(room.takeIf { showPeople && "avatar" in caps }, owner)
    val people = snapshot.orEmpty()
    val viewer = people.find { it.text("session_id") == selectedPerson }
    val inspected = rememberVisitorHike(viewer, owner)
    var markerId by remember(selectedPerson) { mutableStateOf<String?>(null) }
    var following by remember(selectedPerson) { mutableStateOf(false) }
    var savedView by remember { mutableStateOf<MapFocus?>(null) }
    val markerPins = remember(inspected.markers) {
        inspected.markers.map { mark -> MapPin("mark:" + mark.text("id"),
            requireNotNull(mark.coords()), mark.text("title"), waypoint = true) }
    }
    fun dismissVisitor() {
        selectedPerson = null
        savedView?.let { focus = it }
        savedView = null
    }
    LaunchedEffect(viewer, following, inspected.activity) {
        if (viewer == null) {
            if (selectedPerson != null) dismissVisitor()
            return@LaunchedEffect
        }
        if (following) viewer.optJSONObject("center")?.coords()?.let {
            focus = homeFrame(it, 550.0, (size.width / dp).toInt(), (size.height / dp).toInt(), 230)
        }
    }
    LaunchedEffect(inspected.activity) {
        if (inspected.lines.isNotEmpty()) focus = focusBounds(inspected.lines.flatten(),
            (size.width / dp).toInt(), (size.height / dp).toInt(), 265, 18.0)
    }
    val selected = routes.find { it.version == active }
    val currentRoute = selected?.takeIf { showTrails && !it.json.optBoolean("demo") }
    val details = remember { mutableStateMapOf<String, SegmentedTrack>() }
    val detail = currentRoute?.let { details[it.version] }
    val recordState by Recorder.state.collectAsState()
    val history = remember { Store.get(context) }
    val revision by history.historyRevision.collectAsState()
    val account = Api.userId.orEmpty()
    val savedDraft by produceState(false, account, revision) {
        value = withContext(Dispatchers.IO) { history.draft(account) != null }
    }
    val activeHike = recordState.hike?.takeIf { it.owner == account && !it.complete }
    val paused = activeHike?.let { it.pauseReason != null } ?: true.takeIf { savedDraft }
    fun prepare(free: Boolean = false) {
        if (preparing) return
        preparationFailure = false
        preparing = true
        scope.launch {
            try {
                val reference = if (free || paused != null || currentRoute == null) emptyList()
                    else store.fullReference(currentRoute)
                ensureActive()
                if (Api.userId.orEmpty() != account) return@launch
                val channel = chat.room?.takeIf { it.text("destination_id") == place.id && it.text("room_id") == room }
                val entry = MapRecordingEntry(account, roomId = channel?.text("room_id").orEmpty(),
                    roomName = place.name, comments = showComments, destinationId = channel?.text("destination_id"),
                    reference = reference)
                if (actions.mapRecord != null) actions.mapRecord.invoke(entry) else actions.record(reference)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                preparationFailure = true
            } finally {
                preparing = false
            }
        }
    }
    LaunchedEffect(initial.id, owner, reconnect) {
        connection = null
        try {
            val row = Api.get("hiking/spatial-catalog/?destinations=${initial.id}").rows().single { it.text("id") == initial.id }
            place = Place(row)
            room = row.text("room_id").takeIf { it.isNotBlank() && owner != null }
            if (room == null) connection = tr("现场聊天暂未开放 · 重试", "Chat unavailable · Retry")
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            connection = tr("现场连接失败 · 重试", "Connection failed · Retry")
        }
    }
    LaunchedEffect(place.id, place.json.text("boundary_revision")) {
        val descriptor = place.json.optJSONObject("boundary_object") ?: return@LaunchedEffect
        boundary = emptyList()
        try {
            boundary = store.geometry(place.id, descriptor, true)
        } catch (e: CancellationException) { throw e }
        catch (_: Exception) { /* A missing optional overlay does not block map browsing. */ }
    }
    LaunchedEffect(initial.id) {
        delay(1000)
        if (visibility == LiveRouteVisibility.Waiting) visibility = LiveRouteVisibility.Preview
    }
    LaunchedEffect(snapshot) {
        if (snapshot != null) visibility = visibility.receive(snapshot.any { !it.optBoolean("is_mine") && !it.optBoolean("mine") })
    }
    LaunchedEffect(currentRoute?.version, detailRetry) {
        detailFailed = false
        if (currentRoute == null || detail != null) return@LaunchedEffect
        delay(120)
        try {
            val full = store.fullReference(currentRoute)
            ensureActive()
            if (details.size >= 3) details.remove(details.keys.first())
            details[currentRoute.version] = full
        } catch (e: CancellationException) { throw e }
        catch (_: Exception) { detailFailed = true }
    }
    val tracks = remember(routes, selected, detail, showTrails) {
        if (!showTrails) emptyList() else routes.sortedBy { it == selected }.flatMap { route ->
            val segments = if (route == selected) detail?.segments ?: route.preview else route.preview
            segments.map { route.version to it }
        }
    }
    val lines = remember(tracks) { tracks.map { it.second } }
    val colors = remember(tracks, routes, selected) {
        val palette = routes.mapIndexed { index, route -> route.version to trailTint(index) }.toMap()
        tracks.map { (id, _) ->
            val tint = palette.getValue(id)
            if (selected != null && id != selected.version) (tint and 0xffffff) or 0x47000000 else tint
        }
    }
    val visitors = remember(people, viewport?.zoom, selectedPerson) {
        groupVisitors(people.mapNotNull { item ->
            val point = item.optJSONObject("center")?.coords() ?: return@mapNotNull null
            val author = item.optJSONObject("author")
            val mine = item.optBoolean("is_mine") || item.optBoolean("mine")
            MapPin(item.text("session_id"), point, if (mine) tr("我", "Me") else author?.text("name").orEmpty(),
                avatar = author?.text("avatar_url").orEmpty(), visitor = true, mine = mine,
                avatarLook = (item.optJSONObject("look") ?: author?.optJSONObject("avatar_look"))?.toString())
        }, viewport?.zoom ?: 14.0, selectedPerson)
    }
    var chooser by remember { mutableStateOf(emptySet<String>()) }
    // Resolve IDs against each fresh visibility snapshot; never display an expired session.
    val choices = visitors.flatten().filter { it.id in chooser }.sortedWith(compareBy({ it.label }, { it.id }))
    LaunchedEffect(choices.isEmpty()) { if (choices.isEmpty()) chooser = emptySet() }
    fun inspect(id: String) {
        if (people.none { it.text("session_id") == id }) return
        chooser = emptySet()
        keyboard.clearFocus()
        if (selectedPerson == null) savedView = viewport?.let { MapFocus(it.center, it.zoom) }
        selectedPerson = id
    }
    val pins = remember(visitors, place, selected, tracks, chat.room) {
        buildList {
            if (selected == null) place.center?.let { add(MapPin("live-place", it, place.name, waypoint = true)) }
            else {
                addAll(routeEndpoints(tracks.filter { it.first == selected.version }.map { it.second }))
            }
            (chat.room?.rows("places").orEmpty() + place.guide.rows("sights"))
                .distinctBy { it.text("name") }.forEach { sight ->
                    val point = sight.optJSONObject("point")?.coords() ?: sight.coords() ?: return@forEach
                    add(MapPin("sight:" + sight.text("name"), point, sight.text("name"), waypoint = true))
                }
            visitors.forEach { group ->
                add(if (group.size == 1) group.first() else group.first().copy(count = group.size, avatar = null, avatarLook = null))
            }
        }
    }
    LaunchedEffect(refresh, place.count) {
        failed = false
        val all = mutableListOf<Route>()
        try {
            if (routes.isEmpty() || routes.size != place.count || routes.any { it.preview.isEmpty() }) {
                routeBusy = true
                val visited = mutableSetOf<String>()
                var next = ""
                do {
                    if (!visited.add(next)) break
                    val page = Api.get("hiking/destinations/${place.id}/routes/?limit=100" +
                        if (next.isBlank()) "" else "&cursor=${Uri.encode(next)}")
                    all += page.rows().map { Route(it) }
                    next = page.text("next_cursor")
                } while (next.isNotEmpty())
                routes = all.distinctBy { it.version }
                if (routes.none { it.version == active }) active = null
            }
        } catch (e: CancellationException) { throw e }
        catch (_: Exception) {
            failed = true
            if (routes.isEmpty()) routes = all.distinctBy { it.version }
        } finally { routeBusy = false }
    }
    // The full track can extend well beyond the preview. Fit it only if the user
    // has not already moved the camera or chosen a separate focus target.
    var cameraTouched by remember { mutableStateOf(false) }
    fun frameRoute() {
        val points = (detail?.segments ?: selected?.preview).orEmpty().flatten()
            .ifEmpty { routes.flatMap { it.preview.flatten() } }
        val width = (size.width / dp).toInt()
        val height = (size.height / dp).toInt()
        focus = if (points.isEmpty()) place.center?.let { homeFrame(it, 3500.0, width, height, 44) }
            // Keep the outer visitor bubbles clear of the fixed right-hand map buttons.
            // Use route-detail padding once the user explicitly selects a trail.
            else focusBounds(points, if (selected == null) (width - 86).coerceAtLeast(180) else width,
                height, 238, 17.0)
    }
    LaunchedEffect(active, size, recenter) {
        cameraTouched = false
        frameRoute()
    }
    // A network response must not undo a pan, a zoom, or following a visitor.
    LaunchedEffect(routes, detail) {
        if (!cameraTouched && selectedPerson == null && !locating && location == null) frameRoute()
    }
    val permission =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
            grants ->
            if (waitingForShare && grants[Manifest.permission.ACCESS_FINE_LOCATION] == true)
                sharing = duration
            else if (!waitingForShare && grants.values.any { it }) locating = true
            else locationError = true
        }
    fun requestFix(share: Boolean) {
        if (
            context.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) ==
                PackageManager.PERMISSION_GRANTED ||
                (!share &&
                    context.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) ==
                        PackageManager.PERMISSION_GRANTED)
        ) {
            if (share) sharing = duration else locating = true
        } else {
            waitingForShare = share
            context.markLocationRequested()
            permission.launch(
                arrayOf(
                    Manifest.permission.ACCESS_COARSE_LOCATION,
                    Manifest.permission.ACCESS_FINE_LOCATION,
                )
            )
        }
    }
    LaunchedEffect(locating) {
        if (!locating) return@LaunchedEffect
        try {
            cameraTouched = true
            location = context.currentPosition()
            location?.let { focus = homeFrame(it, 1100.0, (size.width / dp).toInt(), (size.height / dp).toInt(), 44) }
                ?: run { locationError = true }
        } finally {
            locating = false
        }
    }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { sharing = 0 }
    LaunchedEffect(sharing, room, owner, "avatar" in caps) {
        val minutes = sharing
        if (minutes == 0) return@LaunchedEffect
        try {
            check(owner != null && room != null && "avatar" in caps)
            val current = requireNotNull(chat.room)
            check(
                current.text("destination_id") == place.id &&
                    current.getInt("boundary_revision") == place.json.getInt("boundary_revision")
            )
            val rings = store.geometry(place.id, place.json.getJSONObject("boundary_object"), true)
            withTimeoutOrNull(minutes * 60_000L) {
                publishPlaceLocation(context.applicationContext, current, rings, true) {}
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            context.message(
                tr("无法继续共享，请确认定位权限及地点边界", "Sharing stopped. Check location and boundary.")
            )
        } finally {
            if (sharing == minutes) sharing = 0
        }
    }
    var hasPhotos by remember { mutableStateOf(false) }
    var confirmExit by remember { mutableStateOf(false) }
    fun exit() { if (hasPhotos) confirmExit = true else close() }
    BackHandler {
        when {
            composing -> keyboard.clearFocus()
            markerId != null -> markerId = null
            selectedPerson != null -> dismissVisitor()
            else -> exit()
        }
    }
    if (confirmExit) AlertDialog(
        onDismissRequest = { confirmExit = false },
        title = { Text(tr("放弃未发送的图片并退出现场？", "Discard unsent photos and leave?")) },
        confirmButton = { TextButton(close) { Text(tr("放弃图片并退出", "Discard and leave"), color = MaterialTheme.colorScheme.error) } },
        dismissButton = { TextButton({ confirmExit = false }) { Text(tr("取消", "Cancel")) } },
    )
    Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surface)) {
        TrailMap(
            Modifier.fillMaxSize(),
            lines = lines + inspected.lines,
            lineColors = colors + List(inspected.lines.size) { 0xff07834e.toInt() },
            location = location,
            pins = pins + nearby.pins + markerPins,
            boundary = boundary,
            hybrid = tile == 3,
            onWindow = { viewport = it },
            onMapReady = { map ->
                val slop = android.view.ViewConfiguration.get(map.context).scaledTouchSlop
                var startX = 0f
                var startY = 0f
                map.setOnTouchListener { _, event ->
                    when (event.actionMasked) {
                        android.view.MotionEvent.ACTION_DOWN -> {
                            if (map.isAnimating) map.controller.stopAnimation(false)
                            startX = event.x
                            startY = event.y
                        }
                        android.view.MotionEvent.ACTION_MOVE -> if (event.pointerCount > 1 ||
                            kotlin.math.hypot(event.x - startX, event.y - startY) > slop) {
                            cameraTouched = true
                            following = false
                        }
                    }
                    false
                }
            },
            focus = focus,
            animateFocus = !following,
            autoFit = false,
            offline = tile == 2,
            satellite = tile == 1,
            attributionBottom = if (viewer == null) attributionHeight else visitorHeight,
            onPin = { id ->
                if (id.startsWith("mark:")) markerId = id.removePrefix("mark:")
                else if (!nearby.select(id)) {
                    visitors.firstOrNull { it.first().id == id }?.let { group ->
                        if (group.size == 1) inspect(id)
                        else {
                            keyboard.clearFocus()
                            chooser = group.map { it.id }.toSet()
                        }
                    }
                }
            },
            onTap = { point ->
                keyboard.clearFocus()
                if (viewer == null && showTrails) closestTrack(point, viewport?.zoom ?: focus?.zoom ?: 14.0, tracks)?.let {
                    active = it
                    visibility = LiveRouteVisibility.Shown
                }
            },
        )
        Column(
            Modifier.fillMaxWidth().statusBarsPadding().padding(14.dp, 6.dp).graphicsLayer {
                alpha = appear.value
            },
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                RoundAction(Icons.Outlined.Close, tr("退出现场", "Close"), ::exit, 46)
                Spacer(Modifier.weight(1f))
                Surface(
                    Modifier.widthIn(max = 200.dp).clickable { onPlace(place) },
                    shape = CircleShape,
                    color = MaterialTheme.colorScheme.surface.copy(.94f),
                ) {
                    Column(
                        Modifier.padding(horizontal = 16.dp, vertical = 5.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Text(
                            place.name,
                            fontWeight = FontWeight.Bold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            when {
                                sharing > 0 -> tr("正在共享位置", "Sharing location")
                                "avatar" !in caps || !showPeople -> tr("地点详情", "Place details")
                                people.isEmpty() -> tr("暂无位置共享", "No shared locations")
                                else -> tr("${people.size} 人共享位置", "${people.size} sharing")
                            },
                            fontSize = 12.sp,
                            color = muted(),
                        )
                    }
                }
                Spacer(Modifier.weight(1f))
                Box {
                    RoundAction(
                        if (sharing > 0) Icons.Outlined.NearMe else Icons.Outlined.MoreHoriz,
                        tr("更多", "More"),
                        { more = true },
                        46,
                    )
                    DropdownMenu(more, { more = false }) {
                        DropdownMenuItem({ Text(tr("队伍", "Teams")) }, {
                            more = false
                            actions.room?.invoke(teamPanelTarget(viewport))
                        }, leadingIcon = { Icon(Icons.Outlined.Group, null) })
                        DropdownMenuItem(
                            { Text(tr("地点详情", "Place details")) },
                            {
                                more = false
                                onPlace(place)
                            },
                        )
                        if (sharing > 0)
                            DropdownMenuItem(
                                { Text(tr("停止共享位置", "Stop sharing")) },
                                {
                                    sharing = 0
                                    more = false
                                },
                            )
                        else if ("avatar" in caps)
                            DropdownMenuItem(
                                { Text(tr("共享我的位置", "Share location")) },
                                {
                                    duration = 0
                                    sharePrompt = true
                                    more = false
                                },
                            )
                        if (room != null) {
                            DropdownMenuItem(
                                { Text(tr("显示现场头像", "Show people")) },
                                { showPeople = !showPeople },
                                leadingIcon = { Checkbox(showPeople, null) },
                            )
                            DropdownMenuItem(
                                { Text(tr("显示弹幕", "Show comments")) },
                                { showComments = !showComments },
                                leadingIcon = { Checkbox(showComments, null) },
                            )
                            DropdownMenuItem(
                                { Text(tr("查看现场人员", "Live participants")) },
                                {
                                    more = false
                                    actions.plan?.invoke("place-map:$room")
                                },
                            )
                        }
                    }
                }
            }
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.Top) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    if (detailFailed && currentRoute != null) FilledTonalButton({ detailRetry++ }) {
                        Text(tr("当前为简图，重试", "Preview only · Retry"), fontSize = 12.sp)
                    }
                    if (showComments && room != null) LiveComments(chat,
                        { room?.let { actions.room?.invoke(it) } },
                        { person -> room?.let { actions.room?.invoke("mapprofile:$it:$person") } })
                }
                Spacer(Modifier.width(4.dp))
                LiveMapControls(showTrails, locating, location != null,
                    { layers = true }, { requestFix(false) }, { visibility = visibility.toggle() },
                    { location = null; recenter++ })
            }
        }
        Column(
            Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                .onSizeChanged { attributionHeight = (it.height / dp).toInt() + 4 }
                .navigationBarsPadding().imePadding()
                .then(if (viewer == null) Modifier else Modifier.height(0.dp).clipToBounds())
                .graphicsLayer {
                    alpha = appear.value
                    translationY = this.size.height * (1f - appear.value)
                }
                .padding(bottom = if (composing) 0.dp else 8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            if (!composing && viewer == null) {
                Box(Modifier.align(Alignment.End).padding(end = 11.dp, bottom = 8.dp)) {
                    LiveMapRecordingButton(paused, preparing, currentRoute?.title) { prepare() }
                }
            }
            androidx.compose.animation.AnimatedVisibility(
                visible = showTrails && !composing && viewer == null,
                enter = slideInVertically(tween(200)) { it } + fadeIn(tween(200)),
                exit = slideOutVertically(tween(200)) { it } + fadeOut(tween(200)),
            ) {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    if (failed) FilledTonalButton({ refresh++ }) {
                        Text(tr("线路未全部加载，轻点重试", "Retry loading routes"))
                    }
                    if (routeBusy && routes.isEmpty() && place.count > 0) CircularProgressIndicator(Modifier.padding(16.dp))
                    else LiveCards(place, routes, selected, store, {
                        active = it
                        visibility = LiveRouteVisibility.Shown
                    }, onRoute, { list = true })
                }
            }
            val roomId = room
            when {
                owner == null -> FilledTonalButton({ actions.plan?.invoke("signin") ?: actions.profile?.invoke() }) {
                    Text(tr("登录后参与现场聊天", "Sign in for live chat"))
                }
                roomId != null -> LiveComposer(chat, showComments,
                    { showComments = !showComments }, { composing = it },
                    { keyboard.clearFocus(); actions.room?.invoke(roomId) }, { reconnect++ },
                    onPhotos = { hasPhotos = it })
                connection != null || chat.error != null -> FilledTonalButton({ reconnect++ }) {
                    Text(connection ?: tr("现场连接失败 · 重试", "Connection failed · Retry"))
                }
                else -> Surface(shape = CircleShape, color = MaterialTheme.colorScheme.surface.copy(.94f)) {
                    Row(Modifier.padding(10.dp), verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                        Text(tr("连接现场…", "Connecting…"))
                    }
                }
            }
        }
        if (viewer != null) Box(Modifier.align(Alignment.BottomCenter)
            .onSizeChanged { visitorHeight = (it.height / dp).toInt() + 4 }.navigationBarsPadding()) {
            key(viewer.text("session_id")) {
                VisitorPanel(viewer, inspected, inspected.markers.find { it.text("id") == markerId },
                    { markerId = null }, following, { following = !following },
                    { person -> room?.let { actions.room?.invoke("mapprofile:$it:$person") } },
                    { direct -> sharing = 0; dismissVisitor(); actions.room?.invoke(direct) },
                    ::dismissVisitor)
            }
        }
    }
    if (choices.isNotEmpty()) ModalBottomSheet(onDismissRequest = { chooser = emptySet() }) {
        LazyColumn(Modifier.navigationBarsPadding().fillMaxWidth(), contentPadding = PaddingValues(horizontal = 18.dp)) {
            item {
                Text(tr("附近共 ${choices.size} 人", "${choices.size} people nearby"),
                    style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
            }
            items(choices, key = { it.id }) { person ->
                Row(Modifier.fillMaxWidth().clickable { inspect(person.id) }.padding(vertical = 12.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                    cn.zhaodk.hiking.social.Portrait(person.label, person.avatar.orEmpty(), size = 40,
                        look = remember(person.avatarLook) { person.avatarLook?.let { JSONObject(it) } })
                    Text(person.label, Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Icon(Icons.Outlined.ChevronRight, null, tint = muted())
                }
            }
        }
    }
    if (layers) LiveLayers(tile, { tile = it }, chat.room != null, showPeople,
        { showPeople = it }, showComments, { showComments = it }, showNearby, changeNearby) { layers = false }
    if (preparationFailure) AlertDialog(
        onDismissRequest = { preparationFailure = false },
        title = { Text(tr("无法准备徒步记录", "Unable to prepare recording")) },
        text = { Text(tr("无法使用这条参考线路，请检查版本、权限和本机空间。", "Check the route version, access and device storage.")) },
        confirmButton = { TextButton({ prepare() }) { Text(tr("重试", "Retry")) } },
        dismissButton = {
            Row {
                if (currentRoute != null) TextButton({ prepare(true) }) { Text(tr("自由记录", "Free hike")) }
                TextButton({ preparationFailure = false }) { Text(tr("取消", "Cancel")) }
            }
        },
    )
    if (locationError) ModalBottomSheet(onDismissRequest = { locationError = false }) {
        val denied = context.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) != PackageManager.PERMISSION_GRANTED
        Column(Modifier.fillMaxWidth().navigationBarsPadding().padding(16.dp),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(if (denied) tr("定位未开启", "Location off") else tr("暂时无法定位", "Location unavailable"),
                fontSize = 22.sp, fontWeight = FontWeight.Bold)
            Text(tr("仍可浏览线路和聊天", "You can still browse routes and chat"), color = muted())
            Button({
                locationError = false
                if (denied) context.startActivity(android.content.Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.fromParts("package", context.packageName, null))) else requestFix(false)
            }, Modifier.fillMaxWidth()) { Text(if (denied) tr("打开设置", "Open settings") else tr("重新定位", "Retry location")) }
            TextButton({ locationError = false }) { Text(tr("继续浏览", "Keep browsing")) }
        }
    }
    if (list)
        ModalBottomSheet(
            onDismissRequest = { list = false },
            containerColor = MaterialTheme.colorScheme.surface,
        ) {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    place.name,
                    fontSize = 22.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                PlaceBookmark(place, store)
                Spacer(Modifier.weight(1f))
                RoundAction(Icons.Outlined.Close, tr("关闭", "Close"), { list = false }, 42)
            }
            LazyColumn(
                Modifier.fillMaxWidth().fillMaxHeight(.92f).navigationBarsPadding(),
                contentPadding = PaddingValues(16.dp),
            ) {
                item {
                    Row(
                        Modifier.fillMaxWidth().heightIn(min = 44.dp).clickable {
                            active = null
                            list = false
                            visibility = LiveRouteVisibility.Shown
                        },
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(tr("全部线路", "All routes"), Modifier.weight(1f), color = pine())
                        if (selected == null) Icon(Icons.Outlined.Check, null, tint = pine())
                    }
                }
                items(routes, key = { it.id }) { route ->
                    RouteRow(
                        route,
                        {
                            active = route.version
                            list = false
                            visibility = LiveRouteVisibility.Shown
                        },
                    ) {
                        if (route.id == selected?.id)
                            Icon(Icons.Outlined.Check, null, tint = pine())
                        Favorite(route, actions.profile)
                    }
                    HorizontalDivider()
                }
                if (routes.isEmpty()) item { Text(tr("暂无线路", "No routes")) }
            }
        }
    if (sharePrompt)
        AlertDialog(
            onDismissRequest = { sharePrompt = false },
            title = { Text(tr("共享我的位置", "Share my location")) },
            text = {
                Column {
                    listOf(0, 15, 30, 60).forEach { minutes ->
                        Row(
                            Modifier.fillMaxWidth().clickable { duration = minutes },
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            RadioButton(duration == minutes, { duration = minutes })
                            Text(
                                if (minutes == 0) tr("不共享", "Do not share")
                                else tr("共享精确位置 · $minutes 分钟", "Precise location · $minutes min")
                            )
                        }
                    }
                    Text(
                        tr(
                            "仅在地点范围内共享精确位置，场外成员也可见。退出现场或进入后台会停止共享。",
                            "People outside the area can see your precise location. Leaving the area, exiting the map or backgrounding the app stops sharing.",
                        ),
                        color = muted(),
                    )
                }
            },
            confirmButton = {
                TextButton({
                    sharePrompt = false
                    if (duration > 0) requestFix(true)
                }) {
                    Text(tr("完成", "Done"))
                }
            },
            dismissButton = { TextButton({ sharePrompt = false }) { Text(tr("取消", "Cancel")) } },
        )
}

internal fun expandLiveCards(dx: Float, dy: Float) = -dy > 34f && -dy > kotlin.math.abs(dx) * 1.5f

@Composable
private fun LiveCards(
    place: Place,
    routes: List<Route>,
    selected: Route?,
    store: RouteStore,
    choose: (String?) -> Unit,
    open: (Route) -> Unit,
    expand: () -> Unit,
) {
    val target = routes.indexOfFirst { it.id == selected?.id } + 1
    val pager = rememberPagerState(initialPage = target) { routes.size + 1 }
    val haptic = LocalHapticFeedback.current
    LaunchedEffect(target) { if (pager.currentPage != target) pager.animateScrollToPage(target) }
    LaunchedEffect(pager.settledPage) {
        if (pager.settledPage != target) {
            choose(routes.getOrNull(pager.settledPage - 1)?.version)
            haptic.performHapticFeedback(
                androidx.compose.ui.hapticfeedback.HapticFeedbackType.TextHandleMove
            )
        }
    }
    BoxWithConstraints(
        Modifier.fillMaxWidth().heightIn(min = 116.dp).pointerInput(routes) {
            // Observe without consuming the horizontal pager's drag.
            awaitEachGesture {
                val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
                while (true) {
                    val event = awaitPointerEvent(PointerEventPass.Initial)
                    val change = event.changes.singleOrNull() ?: break
                    if (change.id != down.id) break
                    if (!change.pressed) {
                        val delta = change.position - down.position
                        if (routes.isNotEmpty() && expandLiveCards(delta.x / density, delta.y / density))
                            expand()
                        break
                    }
                }
            }
        }
    ) {
        val side = maxOf(if (routes.isEmpty()) 16.dp else 27.dp, (maxWidth - 460.dp) / 2)
        HorizontalPager(
            pager,
            modifier = Modifier.fillMaxWidth().padding(top = 4.dp),
            contentPadding = PaddingValues(horizontal = side),
            pageSpacing = 10.dp,
            flingBehavior =
                PagerDefaults.flingBehavior(state = pager, snapPositionalThreshold = .25f),
        ) { page ->
            val index = page - 1
            val route = routes.getOrNull(index)
            Surface(
                Modifier.fillMaxWidth().heightIn(min = 108.dp).clickable {
                    if (page != target) choose(route?.version)
                    else if (route != null) open(route) else if (routes.isNotEmpty()) expand()
                },
                shadowElevation = 3.dp,
                border = BorderStroke(.5.dp, MaterialTheme.colorScheme.onSurface.copy(.07f)),
                shape = RoundedCornerShape(22.dp),
                color = MaterialTheme.colorScheme.surface.copy(.96f),
            ) {
                Row(
                    Modifier.padding(horizontal = 12.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement =
                        Arrangement.spacedBy(if (route == null) 14.dp else 12.dp),
                ) {
                    if (route == null) {
                        Box(
                            Modifier.size(80.dp, 84.dp)
                                .background(Color(0xffdbf0d9), RoundedCornerShape(16.dp)),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(
                                if (routes.isEmpty()) Icons.Outlined.Map else Icons.Outlined.Route,
                                null,
                                Modifier.size(36.dp),
                                tint = Color(0xff006d42),
                            )
                        }
                        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            Text(
                                if (routes.isEmpty()) tr("暂无公开线路", "No public routes")
                                else tr("全部线路", "All routes"),
                                fontSize = 20.sp,
                                lineHeight = 24.sp,
                                fontWeight = FontWeight.Bold,
                            )
                            Text(
                                if (routes.isEmpty()) tr("仍可浏览地图", "Explore the map")
                                else tr("${routes.size} 条线路", "${routes.size} routes"),
                                color = muted(),
                                fontSize = 15.sp,
                                lineHeight = 19.sp,
                            )
                            if (routes.isNotEmpty())
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Icon(
                                        Icons.Outlined.Swipe,
                                        null,
                                        Modifier.size(16.dp),
                                        tint = muted(),
                                    )
                                    Text(
                                        tr("  横滑选择线路", "  Swipe to select a route"),
                                        color = muted(),
                                        fontSize = 12.sp,
                                        lineHeight = 16.sp,
                                    )
                                }
                        }
                    } else {
                        Box(
                            Modifier.size(84.dp, 88.dp)
                                .clip(RoundedCornerShape(14.dp))
                                .background(Color(0xffe1ecde)),
                            contentAlignment = Alignment.Center,
                        ) {
                            RouteLineSample(
                                route.preview,
                                Modifier.fillMaxSize(),
                                Color(trailTint(index)),
                            )
                            if (route.photos.isNotEmpty()) RoutePhoto(store, route, 0, false)
                            else
                                place.photos
                                    .getOrNull(index.coerceAtMost(place.photos.lastIndex))
                                    ?.let {
                                        AsyncImage(
                                            it,
                                            route.title,
                                            Modifier.fillMaxSize(),
                                            contentScale = ContentScale.Crop,
                                        )
                                    }
                        }
                        Column(
                            Modifier.weight(1f),
                            verticalArrangement = Arrangement.spacedBy(7.dp),
                        ) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    route.title,
                                    Modifier.weight(1f),
                                    fontWeight = FontWeight.Bold,
                                    fontSize = 17.sp,
                                    lineHeight = 21.sp,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Icon(
                                    Icons.Outlined.ChevronRight,
                                    tr("线路详情", "Route details"),
                                    Modifier.size(17.dp),
                                    tint = muted(),
                                )
                            }
                            val duration =
                                route.duration
                                    .takeIf { it > 0 }
                                    ?.let {
                                        durationLabel(
                                                it,
                                                java.util.Locale.getDefault().language == "zh",
                                            )
                                            .replace(" ", "")
                                    }
                            val metrics =
                                listOfNotNull(
                                    duration,
                                    route.kilometers,
                                    route.ascent?.let { "↑$it m" },
                                )
                            Text(
                                metrics.joinToString(" · "),
                                color = muted(),
                                fontSize = 14.sp,
                                lineHeight = 18.sp,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Text(
                                    route.difficulty,
                                    Modifier.background(Color(0xff006d42), CircleShape)
                                        .padding(8.dp, 3.dp),
                                    color = Color.White,
                                    fontSize = 12.sp,
                                    lineHeight = 15.sp,
                                    fontWeight = FontWeight.Bold,
                                )
                                if (route.json.optBoolean("demo"))
                                    Text(tr("  示意线路", "  Demo"), color = muted(), fontSize = 12.sp)
                                else if (route.json.text("coverage") != "complete")
                                    Text(
                                        tr("  部分线路", "  Partial"),
                                        color = muted(),
                                        fontSize = 12.sp,
                                    )
                                Spacer(Modifier.weight(1f))
                                Text("$page / ${routes.size}", color = muted(), fontSize = 12.sp)
                            }
                        }
                    }
                }
            }
        }
        if (routes.isNotEmpty())
            Box(
                Modifier.align(Alignment.TopCenter)
                    .offset(y = (-11).dp)
                    .size(76.dp, 44.dp)
                    .clickable(onClickLabel = tr("线路列表", "Routes"), onClick = expand),
                contentAlignment = Alignment.Center,
            ) {
                Spacer(Modifier.size(36.dp, 5.dp).background(Color.Gray.copy(.45f), CircleShape))
            }
    }
}

@Composable
internal fun LiveComposer(
    chat: QuickChat,
    enabled: Boolean,
    toggle: () -> Unit,
    focus: (Boolean) -> Unit,
    full: () -> Unit,
    retry: () -> Unit,
    mention: String? = null,
    onMentionConsumed: () -> Unit = {},
    recording: Boolean = false,
    onPhotos: (Boolean) -> Unit = {},
) {
    val context = LocalContext.current
    val owner = Api.userId.orEmpty()
    val id = chat.roomId.orEmpty()
    val key = "$owner/$id"
    val prefs = remember { context.getSharedPreferences("chat-drafts-" + Api.baseUrl.hashCode(), 0) }
    var draft by remember(key) { mutableStateOf(prefs.getString(key, "").orEmpty()) }
    var images by remember(key) { mutableStateOf<List<Uri>>(emptyList()) }
    var editing by remember(key) { mutableStateOf(false) }
    var attach by remember(key) { mutableStateOf(false) }
    var review by remember(key) { mutableIntStateOf(-1) }
    var high by remember(key) { mutableStateOf(false) }
    var preparing by remember(key) { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val requester = remember { FocusRequester() }
    val manager = LocalFocusManager.current
    val current = chat.room
    val caps = current?.options("capabilities").orEmpty()
    val canText = chat.online && "text" in caps && "send" in caps
    val canPhoto = canText && "image" in caps
    var limit by remember(key) { mutableIntStateOf(1) }
    // The system picker backgrounds the foreground-only room connection.
    LaunchedEffect(current) {
        if (current != null) limit = (current.optJSONObject("limits")?.optInt("photos_per_send", 1) ?: 1).coerceIn(1, 9)
    }
    val busy = preparing || chat.sending
    fun change(value: String) {
        draft = value.take(500)
        prefs.edit().putString(key, draft).apply()
    }
    fun clean(uri: Uri) {
        if (isChatCamera(uri, context.packageName))
            java.io.File(context.cacheDir, "exports/chat/${uri.lastPathSegment}").delete()
    }
    fun remove(uri: Uri) {
        images = images - uri
        clean(uri)
        if (images.isEmpty()) { review = -1; high = false }
    }
    fun select(added: List<Uri>) {
        if (added.isEmpty() || owner != Api.userId) return
        val selected = (images + added).distinct()
        images = selected.take(limit)
        selected.drop(limit).forEach(::clean)
        if (selected.size > limit) context.message(tr("每次最多选择 $limit 张照片", "Choose up to $limit photos"))
        review = images.lastIndex
    }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.GetMultipleContents(), ::select)
    val camera = rememberChatCamera(owner, id, { select(listOf(it)) }, context::message)
    val latest by rememberUpdatedState(images)
    DisposableEffect(key) { onDispose { latest.forEach(::clean) } }
    LaunchedEffect(images.isNotEmpty()) { onPhotos(images.isNotEmpty()) }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { draft = prefs.getString(key, "").orEmpty() }
    LaunchedEffect(mention, recording, canText) {
        if (!canText) return@LaunchedEffect
        if (!mention.isNullOrBlank()) {
            change(draft + "@" + mention.removePrefix("@") + " ")
            onMentionConsumed()
        }
        if (recording || !mention.isNullOrBlank()) requester.requestFocus()
    }
    fun send() {
        if (!canText || busy || current == null) return
        val submitted = draft
        if (images.isEmpty()) {
            chat.send(submitted) {
                if (draft == submitted) change("")
                manager.clearFocus()
            }
        } else if (canPhoto) {
            preparing = true
            val photos = images
            scope.launch {
                try {
                    ChatOutbox(context, owner, id).enqueue(current, submitted, null, photos, high)
                    if (draft == submitted) change("")
                    photos.forEach(::remove)
                    manager.clearFocus()
                } catch (e: CancellationException) { throw e }
                catch (e: Exception) { context.message(e.message ?: tr("图片发送失败", "Couldn't send photo")) }
                finally { preparing = false }
            }
        }
    }
    if (review >= 0 && images.isNotEmpty()) PhotoReview(
        images, review, draft, high, ::change, { high = it }, ::remove, { review = -1 },
        { review = -1; send() },
    )
    if (chat.error != null) FilledTonalButton(retry) { Text(tr("连接中断 · 重试", "Reconnect")) }
    if (images.isNotEmpty()) LazyRow(Modifier.fillMaxWidth().padding(horizontal = 14.dp),
        horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        itemsIndexed(images) { index, uri ->
            Box {
                AsyncImage(uri, tr("图片", "Photo"),
                    Modifier.size(66.dp).clip(RoundedCornerShape(10.dp)).clickable(enabled = !busy) { review = index },
                    contentScale = ContentScale.Crop)
                IconButton({ remove(uri) }, Modifier.align(Alignment.TopEnd).size(24.dp)
                    .background(Color.Black.copy(.65f), CircleShape), enabled = !busy) {
                    Icon(Icons.Outlined.Close, tr("移除", "Remove"), Modifier.size(14.dp), tint = Color.White)
                }
            }
        }
    }
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 14.dp),
        horizontalArrangement = Arrangement.spacedBy(10.dp),
        verticalAlignment = Alignment.Bottom,
    ) {
        if (canPhoto && (editing || images.isNotEmpty())) {
            RoundAction(Icons.Outlined.Add,
                tr("选照片或拍照", "Select or take photo"), { if (!busy) attach = true }, 46)
        }
        if (attach) {
            DropdownMenu(attach, { attach = false }) {
                DropdownMenuItem({ Text(tr("从相册选择", "Choose photos")) }, {
                    attach = false
                    if (images.size < limit) picker.launch("image/*") else review = 0
                }, leadingIcon = { Icon(Icons.Outlined.PhotoLibrary, null) })
                DropdownMenuItem({ Text(tr("拍照", "Camera")) }, {
                    attach = false
                    if (images.size < limit) camera() else review = 0
                }, leadingIcon = { Icon(Icons.Outlined.PhotoCamera, null) })
            }
        }
        Surface(Modifier.weight(1f), shape = RoundedCornerShape(23.dp),
            color = MaterialTheme.colorScheme.surface.copy(.93f),
            border = BorderStroke(.7.dp, MaterialTheme.colorScheme.onSurface.copy(.09f))) {
            Row(Modifier.padding(start = 16.dp, end = 6.dp).heightIn(min = 46.dp),
                verticalAlignment = Alignment.CenterVertically) {
                BasicTextField(
                    draft, ::change,
                    Modifier.weight(1f).testTag("chat.composer").focusRequester(requester)
                        .onFocusChanged { editing = it.isFocused; focus(it.isFocused) }
                        .padding(vertical = 10.dp),
                    enabled = canText, readOnly = busy, maxLines = 3,
                    textStyle = LocalTextStyle.current.copy(color = MaterialTheme.colorScheme.onSurface),
                    decorationBox = { input ->
                        Box {
                            if (draft.isEmpty()) {
                                val title = current?.text("title").orEmpty()
                                Text(when {
                                    current == null -> tr("连接现场…", "Connecting…")
                                    !chat.online -> tr("连接后可发送消息", "Reconnect to send")
                                    !canText -> tr("当前会话只读", "Read only")
                                    title.isNotEmpty() -> tr("发到$title…", "Send to $title…")
                                    else -> tr("说点什么…", "Say something…")
                                }, color = muted(), maxLines = 1, overflow = TextOverflow.Ellipsis)
                            }
                            input()
                        }
                    },
                )
                if (editing) IconButton({ manager.clearFocus() }, Modifier.size(44.dp)) {
                    Icon(Icons.Outlined.KeyboardArrowDown, tr("收起键盘", "Hide keyboard"), tint = pine())
                } else if (canPhoto && images.isEmpty()) IconButton({ attach = true }, Modifier.size(44.dp)) {
                    Icon(Icons.Outlined.Photo, tr("添加图片", "Add photo"), tint = pine())
                }
            }
        }
        if (editing || recording || images.isNotEmpty()) {
            FilledIconButton(::send, Modifier.size(46.dp).testTag("chat.send"),
                enabled = !busy && canText && (draft.isNotBlank() || (images.isNotEmpty() && canPhoto))) {
                if (busy) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                else Icon(Icons.Outlined.ArrowUpward, tr("发送", "Send"))
            }
        } else {
            Surface(shape = CircleShape, color = if (enabled) Color(0xffc5decf) else MaterialTheme.colorScheme.surface) {
                IconButton(toggle, Modifier.size(46.dp).testTag("chat.toggleComments").semantics {
                    contentDescription = if (enabled) tr("隐藏弹幕", "Hide comments") else tr("显示弹幕", "Show comments")
                }) {
                    Text(tr("弹", "Aa"), fontWeight = FontWeight.Bold, fontSize = 20.sp,
                        color = if (enabled) Color(0xff045e2e) else muted())
                }
            }
            Box(Modifier.testTag("chat.toggleMap")) {
                RoundAction(Icons.Outlined.ChatBubbleOutline, tr("打开群聊", "Open group chat"), full, 46)
                val unread = chat.unreadCount
                if (unread > 0) Box(Modifier.align(Alignment.TopEnd).offset(4.dp, (-4).dp)
                    .background(Color(0xffff3b30), CircleShape).border(1.dp, Color.White.copy(.9f), CircleShape)
                    .defaultMinSize(20.dp, 20.dp).padding(horizontal = 5.dp), contentAlignment = Alignment.Center) {
                    Text(if (unread > 99) "99+" else "$unread", color = Color.White, fontSize = 11.sp, fontWeight = FontWeight.Bold)
                }
            }
        }
    }
}
