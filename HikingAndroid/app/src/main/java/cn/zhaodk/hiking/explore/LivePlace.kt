package cn.zhaodk.hiking.explore

import android.Manifest
import android.content.pm.PackageManager
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.pager.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.lifecycle.*
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import cn.zhaodk.hiking.core.*
import cn.zhaodk.hiking.social.CHAT
import cn.zhaodk.hiking.social.Portrait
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
private fun visitors(roomId: String?, owner: String?): List<JSONObject> {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var latest by remember(roomId, owner) { mutableStateOf<List<JSONObject>>(emptyList()) }
    LaunchedEffect(roomId, owner, lifecycle) {
        if (roomId == null || owner == null) return@LaunchedEffect
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            val buffer = PositionAccumulator(roomId, false)
            var points = emptyList<JSONObject>()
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
                        latest = activeVisitors(points, Instant.now())
                        delay(1000)
                    }
                }
            } finally {
                latest = emptyList()
            }
        }
    }
    return latest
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
    close: () -> Unit,
) {
    val initial = group.place ?: return
    val owner = Api.userId?.takeUnless { Api.guest }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val keyboard = LocalFocusManager.current
    val size = LocalWindowInfo.current.containerSize
    val dp = LocalDensity.current.density
    var place by remember { mutableStateOf(initial) }
    var routes by remember { mutableStateOf(group.routes) }
    var active by remember { mutableStateOf<String?>(null) }
    var failed by remember { mutableStateOf(false) }
    var refresh by remember { mutableIntStateOf(0) }
    var more by remember { mutableStateOf(false) }
    var layers by remember { mutableStateOf(false) }
    var list by remember { mutableStateOf(false) }
    var tile by remember { mutableIntStateOf(initialTile) }
    var showPeople by remember { mutableStateOf(true) }
    var showComments by remember { mutableStateOf(true) }
    var showTrails by remember { mutableStateOf(true) }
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
    val room = place.json.text("room_id").takeIf { it.isNotBlank() && owner != null }
    val chat = key(refresh) { rememberQuickChat(room) }
    val caps = chat.room?.options("capabilities").orEmpty()
    val people = visitors(room.takeIf { showPeople && "avatar" in caps }, owner)
    val viewer = people.find { it.text("session_id") == selectedPerson }
    val selected = routes.find { it.id == active }
    val visible = if (!showTrails) emptyList() else selected?.let { listOf(it) } ?: routes
    val lines = remember(visible) { visible.flatMap { it.preview } }
    val colors =
        remember(visible, routes) {
            visible.flatMap { item -> item.preview.map { trailTint(routes.indexOf(item)) } }
        }
    val pins =
        remember(people) {
            people.mapNotNull { item ->
                val point = item.optJSONObject("center")?.coords() ?: return@mapNotNull null
                MapPin(
                    item.text("session_id"),
                    point,
                    item.optJSONObject("author")?.text("name").orEmpty(),
                    avatar = item.optJSONObject("author")?.text("avatar_url").orEmpty(),
                )
            }
        }
    LaunchedEffect(refresh) {
        failed = false
        try {
            val row =
                Api.get("hiking/spatial-catalog/?destinations=${initial.id}").rows().single {
                    it.text("id") == initial.id
                }
            place = Place(row)
            if (routes.size != place.count || routes.any { it.preview.isEmpty() }) {
                val all = mutableListOf<Route>()
                val visited = mutableSetOf<String>()
                var next = ""
                do {
                    check(visited.add(next))
                    val page =
                        Api.get(
                            "hiking/destinations/${place.id}/routes/?limit=100" +
                                if (next.isBlank()) "" else "&cursor=${Uri.encode(next)}"
                        )
                    all += page.rows().map { Route(it) }
                    next = page.text("next_cursor")
                } while (next.isNotEmpty())
                routes = all.distinctBy { it.id }
                if (routes.none { it.id == active }) active = null
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        }
    }
    LaunchedEffect(lines, size, tile) {
        val points = lines.flatten().ifEmpty { listOfNotNull(place.center) }
        focus =
            focusBounds(
                points,
                (size.width / dp).toInt(),
                (size.height / dp).toInt(),
                if (showTrails) 300 else 150,
                if (lines.isEmpty()) 12.0 else 16.0,
            )
    }
    val permission =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
            grants ->
            if (waitingForShare && grants[Manifest.permission.ACCESS_FINE_LOCATION] == true)
                sharing = duration
            else if (!waitingForShare && grants.values.any { it }) locating = true
            else context.message(tr("未获得定位权限", "Location permission denied"))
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
            location = context.currentPosition()
            location?.let { focus = MapFocus(it, 15.0) }
                ?: context.message(tr("暂时无法定位", "Location unavailable"))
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
    BackHandler { if (composing) keyboard.clearFocus() else close() }
    Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surface)) {
        TrailMap(
            Modifier.fillMaxSize(),
            lines = lines,
            lineColors = colors,
            location = location,
            pins = pins,
            focus = focus,
            autoFit = false,
            offline = tile == 2,
            satellite = tile == 1,
            attributionBottom = 98,
            onPin = { selectedPerson = it },
            onTap = { keyboard.clearFocus() },
        )
        Column(
            Modifier.fillMaxWidth().statusBarsPadding().padding(14.dp, 6.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                RoundAction(Icons.Outlined.Close, tr("退出现场", "Close"), close, 46)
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
                Surface(shape = CircleShape, color = MaterialTheme.colorScheme.surface.copy(.93f)) {
                    TextButton({ list = true }) {
                        Icon(Icons.Outlined.List, null)
                        Text(tr("全部线路", "All routes"))
                    }
                }
                Spacer(Modifier.weight(1f))
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Box {
                        RoundAction(
                            Icons.Outlined.Layers,
                            tr("图层", "Layers"),
                            { layers = true },
                            46,
                        )
                        DropdownMenu(layers, { layers = false }) {
                            listOf(
                                    tr("标准地图", "Standard"),
                                    tr("卫星地图", "Satellite"),
                                    tr("离线底图", "Offline"),
                                )
                                .forEachIndexed { i, name ->
                                    if (i != 2 || context.rasterMap().exists())
                                        DropdownMenuItem(
                                            { Text(name) },
                                            {
                                                tile = i
                                                layers = false
                                            },
                                            leadingIcon = {
                                                if (tile == i) Icon(Icons.Outlined.Check, null)
                                            },
                                        )
                                }
                        }
                    }
                    RoundAction(
                        Icons.Outlined.NearMe,
                        tr("定位到我", "Locate me"),
                        { requestFix(false) },
                        46,
                    )
                    RoundAction(
                        if (showTrails) Icons.Outlined.Visibility else Icons.Outlined.VisibilityOff,
                        tr("显示线路", "Show routes"),
                        { showTrails = !showTrails },
                        46,
                    )
                }
            }
        }
        Column(
            Modifier.align(Alignment.BottomCenter)
                .navigationBarsPadding()
                .imePadding()
                .padding(bottom = 8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            if (showComments && !composing && room != null) {
                Column(
                    Modifier.fillMaxWidth().padding(horizontal = 14.dp),
                    verticalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    chat.messages.takeLast(3).forEach { msg ->
                        val author = msg.optJSONObject("author")
                        val name = author?.text("name").orEmpty().ifBlank { tr("徒友", "Hiker") }
                        Row(
                            Modifier.fillMaxWidth(.83f)
                                .wrapContentWidth(Alignment.Start)
                                .background(Color(0xcc18291f), CircleShape)
                                .clickable { actions.room?.invoke(room) }
                                .padding(6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Portrait(name, author?.text("avatar_url").orEmpty(), size = 28)
                            Text(
                                "  $name  ",
                                color = Color(0xff9dddc0),
                                fontSize = 14.sp,
                                maxLines = 1,
                            )
                            Text(
                                msg.text("body"),
                                color = Color.White,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                    }
                }
            }
            if (!composing) {
                Button(
                    {
                        if (selected == null || selected.json.optBoolean("demo"))
                            actions.record(emptyList())
                        else
                            scope.launch {
                                preparing = true
                                try {
                                    val metadata = store.route(selected)
                                    check(!metadata.json.optBoolean("demo"))
                                    actions.record(metadata.track(store.reference(metadata)))
                                } catch (e: CancellationException) {
                                    throw e
                                } catch (_: Exception) {
                                    context.message(tr("完整轨迹不可用", "Complete track unavailable"))
                                } finally {
                                    preparing = false
                                }
                            }
                    },
                    enabled = !preparing,
                    colors = ButtonDefaults.buttonColors(containerColor = Color(0xff1f4933)),
                ) {
                    Icon(Icons.Outlined.Hiking, null)
                    Text(
                        if (selected == null || selected.json.optBoolean("demo"))
                            tr("记录徒步", "Record hike")
                        else tr("跟随线路", "Follow route")
                    )
                }
                if (failed)
                    FilledTonalButton({ refresh++ }) {
                        Text(tr("线路未全部加载，轻点重试", "Retry loading routes"))
                    }
                if (showTrails)
                    LiveCards(
                        place,
                        routes,
                        selected,
                        store,
                        { active = it },
                        onRoute,
                        { list = true },
                    )
            }
            when {
                owner == null ->
                    FilledTonalButton({ actions.profile?.invoke() }) {
                        Text(tr("登录后参与现场聊天", "Sign in for live chat"))
                    }
                room != null ->
                    LiveComposer(
                        chat,
                        showComments,
                        { showComments = !showComments },
                        { composing = it },
                        { actions.room?.invoke(room) },
                        { refresh++ },
                    )
                else -> FilledTonalButton({ onPlace(place) }) { Text(tr("地点详情", "Place details")) }
            }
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
                            showTrails = true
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
                            active = route.id
                            list = false
                            showTrails = true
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
    if (viewer != null)
        AlertDialog(
            onDismissRequest = { selectedPerson = null },
            title = {
                val author = viewer.optJSONObject("author")
                val name = author?.text("name").orEmpty()
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Portrait(
                        name,
                        author?.text("avatar_url").orEmpty(),
                        size = 44,
                        look = author?.optJSONObject("avatar_look"),
                    )
                    Text(name)
                }
            },
            text = {
                Text(
                    listOf(tr("正在共享位置", "Sharing location"), viewer.text("label"))
                        .filter { it.isNotBlank() }
                        .joinToString(" · ")
                )
            },
            confirmButton = {
                TextButton({
                    selectedPerson = null
                    room?.let { actions.room?.invoke(it) }
                }) {
                    Text(tr("现场聊天", "Chat"))
                }
            },
            dismissButton = { TextButton({ selectedPerson = null }) { Text(tr("关闭", "Close")) } },
        )
}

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
            choose(routes.getOrNull(pager.settledPage - 1)?.id)
            haptic.performHapticFeedback(
                androidx.compose.ui.hapticfeedback.HapticFeedbackType.TextHandleMove
            )
        }
    }
    BoxWithConstraints(
        Modifier.fillMaxWidth().heightIn(min = 116.dp).pointerInput(routes) {
            var travel = 0f
            detectVerticalDragGestures(
                onDragStart = { travel = 0f },
                onDragEnd = { if (travel < -34.dp.toPx() && routes.isNotEmpty()) expand() },
            ) { _, dy ->
                travel += dy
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
                    if (page != target) choose(route?.id)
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
private fun LiveComposer(
    chat: QuickChat,
    enabled: Boolean,
    toggle: () -> Unit,
    focus: (Boolean) -> Unit,
    full: () -> Unit,
    retry: () -> Unit,
) {
    var draft by remember(chat) { mutableStateOf("") }
    val manager = LocalFocusManager.current
    val canText = "text" in chat.room?.options("capabilities").orEmpty()
    fun send() {
        val submitted = draft
        chat.send(submitted) {
            if (draft == submitted) draft = ""
            manager.clearFocus()
        }
    }
    if (chat.error != null) FilledTonalButton(retry) { Text(tr("连接中断 · 重试", "Reconnect")) }
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 14.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Surface(Modifier.weight(1f), shape = CircleShape) {
            BasicTextField(
                draft,
                { draft = it.take(500) },
                Modifier.fillMaxWidth().padding(16.dp, 13.dp).onFocusChanged {
                    focus(it.isFocused)
                },
                enabled = canText && !chat.sending,
                singleLine = true,
                textStyle =
                    LocalTextStyle.current.copy(color = MaterialTheme.colorScheme.onSurface),
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
                keyboardActions = KeyboardActions(onSend = { send() }),
                decorationBox = { input ->
                    Box {
                        if (draft.isEmpty())
                            Text(
                                when {
                                    chat.room == null -> tr("连接现场…", "Connecting…")
                                    !canText -> tr("当前会话只读", "Read only")
                                    else -> tr("说点什么…", "Say something…")
                                },
                                color = muted(),
                                maxLines = 1,
                            )
                        input()
                    }
                },
            )
        }
        if (draft.isNotBlank()) RoundAction(Icons.Outlined.Send, tr("发送", "Send"), ::send, 46)
        else
            Surface(
                shape = CircleShape,
                color = if (enabled) Color(0xffbae6b0) else MaterialTheme.colorScheme.surface,
            ) {
                IconButton(toggle) {
                    Text(
                        tr("弹", "Aa"),
                        fontWeight = FontWeight.Bold,
                        color = if (enabled) Color(0xff0e4930) else muted(),
                    )
                }
            }
        RoundAction(Icons.Outlined.ChatBubbleOutline, tr("现场聊天", "Chat"), full, 46)
    }
}
