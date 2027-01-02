package cn.zhaodk.hiking.social

import android.Manifest.permission.ACCESS_COARSE_LOCATION
import android.Manifest.permission.ACCESS_FINE_LOCATION
import android.content.pm.PackageManager.PERMISSION_GRANTED
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import cn.zhaodk.hiking.core.AccountScope
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.MapRecordingEntry
import cn.zhaodk.hiking.explore.LatLon
import cn.zhaodk.hiking.explore.LiveComments
import cn.zhaodk.hiking.explore.LiveComposer
import cn.zhaodk.hiking.explore.LiveLayers
import cn.zhaodk.hiking.explore.LiveMapControls
import cn.zhaodk.hiking.explore.LiveMapRecordingButton
import cn.zhaodk.hiking.explore.MapPin
import cn.zhaodk.hiking.explore.coords
import cn.zhaodk.hiking.explore.metersBetween
import cn.zhaodk.hiking.explore.MapFocus
import cn.zhaodk.hiking.explore.Place
import cn.zhaodk.hiking.explore.RoundAction
import cn.zhaodk.hiking.explore.RouteStore
import cn.zhaodk.hiking.explore.SegmentedTrack
import cn.zhaodk.hiking.explore.TrailMap
import cn.zhaodk.hiking.explore.currentPosition
import cn.zhaodk.hiking.explore.focusBounds
import cn.zhaodk.hiking.explore.trailTint
import cn.zhaodk.hiking.recording.Recorder
import java.time.Duration
import java.time.Instant
import kotlinx.coroutines.*
import org.json.JSONObject

@Composable
internal fun Positions(nav: Navigation, roomId: String) {
    val owner = Api.userId ?: return
    var retry by remember { mutableIntStateOf(0) }
    val chat = key(retry) { rememberQuickChat(roomId) }
    // A system photo picker stops the foreground feed. Keep its launcher and
    // map camera mounted without retaining messages, members or share permission.
    var shell by remember(chat) { mutableStateOf<JSONObject?>(null) }
    val fresh = chat.room
    LaunchedEffect(fresh, chat.error) {
        if (fresh != null) {
            val data = fresh.optJSONObject("team")
            shell = if (data != null && fresh.str("state") == "open") obj(
                "state" to "open", "revision" to fresh.optInt("revision"),
                "team" to obj("plan_id" to data.str("plan_id"),
                    "route_version_id" to data.str("route_version_id"),
                    "member_revision" to data.optInt("member_revision"))
            ) else null
        } else if (chat.error != null) shell = null
    }
    val room = fresh ?: shell?.takeIf { chat.error == null }
    val team = room?.optJSONObject("team")
    val intro = remember { Animatable(0f) }
    LaunchedEffect(roomId) { intro.animateTo(1f, tween(230)) }
    Box(Modifier.fillMaxSize().graphicsLayer {
        translationX = size.width * .2f * (1f - intro.value)
        alpha = .4f + .6f * intro.value
    }) {
        when {
            room == null -> {
                Box(Modifier.statusBarsPadding()) { Bar("队伍", nav::back) }
                if (chat.error == null) CircularProgressIndicator(Modifier.align(Alignment.Center), color = pine)
                else Empty("暂时无法进入队伍", chat.error.orEmpty(), Icons.Outlined.GroupOff) {
                    Primary("重新加载") { retry++ }
                }
            }
            team == null || room.str("state") != "open" ->
                Box(Modifier.statusBarsPadding().navigationBarsPadding()) { Conversation(nav, roomId) }
            else -> {
                var showPeople by rememberSaveable { mutableStateOf(true) }
                var comments by rememberSaveable { mutableStateOf(true) }
                var routes by rememberSaveable { mutableStateOf(true) }
                var tile by rememberSaveable { mutableIntStateOf(0) }
                key(roomId, room.optInt("revision"), team.optInt("member_revision"), team.str("route_version_id")) {
                    TeamMap(nav, roomId, owner, chat, room, team, showPeople, { showPeople = it },
                        comments, { comments = it }, routes, { routes = it }, tile, { tile = it }) { retry++ }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun TeamMap(
    nav: Navigation, roomId: String, owner: String, chat: QuickChat,
    room: JSONObject, team: JSONObject, people: Boolean, setPeople: (Boolean) -> Unit,
    comments: Boolean, setComments: (Boolean) -> Unit, routes: Boolean, setRoutes: (Boolean) -> Unit,
    tile: Int, setTile: (Int) -> Unit, retry: () -> Unit,
) {
    val plan = team.getString("plan_id")
    val version = team.str("route_version_id").takeIf { it.isNotBlank() }
    val caps = room.options("capabilities")
    val canShare = "team_live" in caps
    val context = LocalContext.current
    val keyboard = LocalFocusManager.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val recorder by Recorder.state.collectAsState()
    val currentHike = recorder.hike?.takeIf { it.owner == owner }
    val recordingHere = recordingOnTeam(currentHike, owner, plan)
    val store = remember { RouteStore(context) }
    val width = LocalWindowInfo.current.containerSize.width
    val height = LocalWindowInfo.current.containerSize.height
    val density = LocalDensity.current.density
    val bottomInset = WindowInsets.navigationBars.getBottom(LocalDensity.current) / density
    val scope = rememberCoroutineScope()
    var now by remember { mutableStateOf(Instant.now()) }
    var place by remember { mutableStateOf<Place?>(null) }
    var boundary by remember { mutableStateOf<List<List<LatLon>>>(emptyList()) }
    var reference by remember { mutableStateOf<SegmentedTrack?>(null) }
    var routeFailed by remember { mutableStateOf(false) }
    var reload by remember { mutableIntStateOf(0) }
    var preparing by remember { mutableStateOf(false) }
    var prepareError by remember { mutableStateOf<String?>(null) }
    var composing by remember { mutableStateOf(false) }
    var mention by remember { mutableStateOf<String?>(null) }
    var focus by remember { mutableStateOf<MapFocus?>(null) }
    var locating by remember { mutableStateOf(false) }
    var location by remember { mutableStateOf<LatLon?>(null) }
    var relocated by remember { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    var layers by remember { mutableStateOf(false) }
    var roster by remember { mutableStateOf(false) }
    var person by remember { mutableStateOf<String?>(null) }
    var confirm by remember { mutableStateOf(false) }
    var duration by remember { mutableIntStateOf(0) }
    var expiry by remember { mutableStateOf<Instant?>(null) }
    var notice by remember { mutableStateOf("") }
    var requestMinutes by remember { mutableIntStateOf(0) }
    val positions = monitorTeam(owner, roomId, plan, team.optInt("member_revision", -1), people && canShare, reload)
    val serverNow = now.plusMillis(positions.offset)
    val teammates = positions.rows.mapNotNull { teamPosition(it, serverNow, recorder.current.takeIf { currentHike != null }) }
    val selected = teammates.firstOrNull { it.pin.id == person }
    val active = canShare && recordingHere && !positions.revoked
    val latestAllowed by rememberUpdatedState(active)
    val lines = reference?.segments.orEmpty()
    val latestLines by rememberUpdatedState(lines)
    val title = room.str("title").ifBlank { "连接中" }
    var hasPhotos by remember { mutableStateOf(false) }
    var pendingExit by remember { mutableStateOf<(() -> Unit)?>(null) }
    fun leave(action: () -> Unit) {
        if (hasPhotos) pendingExit = action else action()
    }
    val openChat = { leave { nav.room(roomId) } }
    fun profile(id: String) { leave { nav.go(Page("person", id, roomId)) } }
    fun center(point: LatLon) {
        focus = MapFocus(point, 16.0)
        relocated = true
    }
    fun fit() {
        val points = (if (routes) lines.flatten() else emptyList())
            .ifEmpty { boundary.flatten() }
            .ifEmpty { listOfNotNull(place?.center) }
            .ifEmpty { teammates.map { it.pin.point } }
        focus = focusBounds(points, (width / density).toInt(), (height / density).toInt(), (210 + bottomInset).toInt(),
            if (points.size == 1) 14.0 else 16.0)
        relocated = false
    }
    fun prepare(free: Boolean = false) {
        if (preparing || chat.room == null || !lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) return
        prepareError = null
        preparing = true
        scope.launch {
            try {
                withContext(AccountScope(owner)) {
                    val existing = Recorder.state.value.hike
                    val useRoute = existing == null && !free && routes && version != null
                    val track = if (!useRoute) null else
                        store.verifiedTeamRoute(requireNotNull(version), place?.id ?: room.str("destination_id"))
                    ensureActive()
                    if (owner != Api.userId || chat.room == null ||
                        !lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) return@withContext
                    val entry = MapRecordingEntry(owner, roomId, title, plan, comments, place?.id, track ?: emptyList())
                    nav.mapRecord(entry)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                prepareError = e.message ?: "无法使用这条参考线路，请检查版本、权限和本机空间。"
            } finally {
                preparing = false
            }
        }
    }
    LaunchedEffect(plan, reload) {
        withContext(AccountScope(owner)) {
            val destination = room.str("destination_id").ifBlank {
                try { Api.get(CHAT + "plan-live/$plan/").str("destination_id") }
                catch (e: CancellationException) { throw e }
                catch (_: Exception) { "" }
            }
            if (version != null) launch {
                routeFailed = false
                try {
                    reference = store.verifiedTeamRoute(version, destination)
                } catch (e: CancellationException) { throw e }
                catch (_: Exception) { routeFailed = true }
            }
            if (validId(destination)) {
                try {
                    val data = Api.get("hiking/destinations/$destination/")
                    val destinationPlace = Place(data)
                    if (destinationPlace.id == destination) {
                        place = destinationPlace
                        data.optJSONObject("boundary_object")?.let { boundary = store.geometry(destination, it, true) }
                    }
                } catch (e: CancellationException) { throw e }
                catch (_: Exception) { /* Even with no place outline a team may still chat. */ }
            }
        }
    }
    LaunchedEffect(routes, lines, place, boundary, width, height) {
        if (!relocated) fit()
    }
    LaunchedEffect(teammates.isEmpty()) {
        if (!relocated && focus == null && teammates.isNotEmpty()) fit()
    }
    LaunchedEffect(lifecycle) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (isActive) {
                now = Instant.now()
                delay(1000)
            }
        }
    }
    LaunchedEffect(person, selected?.pin?.id) { if (selected == null) person = null }
    LaunchedEffect(notice) { if (notice.isNotBlank()) { delay(4000); notice = "" } }
    val permissions = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { grants ->
        val minutes = requestMinutes
        requestMinutes = 0
        when {
            minutes > 0 && active && grants[ACCESS_FINE_LOCATION] == true -> duration = minutes
            minutes > 0 -> notice = "未获得精确定位权限"
            grants.values.any { it } -> locating = true
            else -> notice = "暂时无法定位"
        }
    }
    fun locate(minutes: Int) {
        if (context.checkSelfPermission(ACCESS_FINE_LOCATION) == PERMISSION_GRANTED) {
            if (minutes == 0) locating = true else if (active) duration = minutes
        } else {
            requestMinutes = minutes
            permissions.launch(arrayOf(ACCESS_COARSE_LOCATION, ACCESS_FINE_LOCATION))
        }
    }
    LaunchedEffect(locating) {
        if (locating) try {
            location = context.currentPosition()
            location?.let(::center) ?: run { notice = "暂时无法定位" }
        } finally { locating = false }
    }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) {
        duration = 0
        roster = false
        person = null
        confirm = false
        menu = false
        layers = false
        requestMinutes = 0
    }
    LaunchedEffect(duration, active) {
        val minutes = duration
        if (minutes == 0 || !active) {
            duration = 0
            expiry = null
            return@LaunchedEffect
        }
        try {
            withContext(AccountScope(owner)) {
                share(context.applicationContext, team, minutes, route = { latestLines },
                    onExpiry = { expiry = it },
                    authorized = {
                        latestAllowed && lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) &&
                            recordingOnTeam(Recorder.state.value.hike, owner, plan)
                    }) { notice = it }
            }
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) { notice = e.message ?: "位置共享失败" }
        finally { if (duration == minutes) duration = 0 }
    }

    BackHandler { if (composing) keyboard.clearFocus() else leave(nav::back) }
    pendingExit?.let { action ->
        AlertDialog(onDismissRequest = { pendingExit = null }, title = { Text("放弃未发送的图片？") },
            confirmButton = {
                TextButton({ pendingExit = null; action() }) {
                    Text("放弃图片并继续", color = MaterialTheme.colorScheme.error)
                }
            }, dismissButton = { TextButton({ pendingExit = null }) { Text("取消") } })
    }
    Box(Modifier.fillMaxSize()) {
        val visibleLines = if (routes) lines else emptyList()
        val landmarks = remember(visibleLines, room, place, reference) {
            buildList {
                if (reference == null) place?.center?.let { add(MapPin("place", it, place?.name.orEmpty(), waypoint = true)) }
                val start = visibleLines.firstOrNull()?.firstOrNull()
                val end = visibleLines.lastOrNull()?.lastOrNull()
                if (start != null) add(MapPin("start", start, "起点", endpoint = true))
                if (start != null && end != null && metersBetween(start, end) > 25)
                    add(MapPin("end", end, "终点", endpoint = true))
                (room.rows("places") + place?.guide?.rows("sights").orEmpty())
                    .distinctBy { it.str("name") }.forEach { sight ->
                        val point = sight.optJSONObject("point")?.coords() ?: sight.coords() ?: return@forEach
                        add(MapPin("sight:" + sight.str("name"), point, sight.str("name"), waypoint = true))
                    }
            }
        }
        TrailMap(Modifier.fillMaxSize(), lines = visibleLines, lineColors = visibleLines.map { trailTint(0) },
            pins = landmarks + teammates.map { it.pin },
            boundary = boundary, focus = focus, location = location, autoFit = false,
            offline = tile == 2, satellite = tile == 1, hybrid = tile == 3,
            attributionBottom = (if (canShare) 216 else 150) + bottomInset.toInt(),
            onTap = { keyboard.clearFocus() }, onPin = { person = it })
        Row(Modifier.fillMaxWidth().statusBarsPadding().padding(horizontal = 12.dp, vertical = 6.dp),
            horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
            RoundAction(Icons.Outlined.ChevronLeft, "返回", { leave(nav::back) }, 46)
            Surface(Modifier.widthIn(max = 220.dp), shape = CircleShape,
                color = MaterialTheme.colorScheme.surface.copy(.92f), shadowElevation = 1.dp) {
                Text("$title · 队伍", Modifier.padding(horizontal = 14.dp, vertical = 5.dp),
                    fontSize = 17.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Box {
                RoundAction(if (duration > 0) Icons.Outlined.NearMe else Icons.Outlined.MoreHoriz,
                    "位置共享与更多操作", { menu = true }, 46)
                DropdownMenu(menu, { menu = false }) {
                    if (canShare) DropdownMenuItem({ Text("查看队员位置") },
                        { setPeople(!people); menu = false }, trailingIcon = { Switch(people, null) })
                    if (place?.json?.str("source_kind") == "osm") {
                        val uri = LocalUriHandler.current
                        DropdownMenuItem({ Text("边界数据 © OpenStreetMap contributors · ODbL") },
                            { menu = false; uri.openUri("https://www.openstreetmap.org/copyright") })
                    }
                    HorizontalDivider()
                    DropdownMenuItem({ Text("聊天记录") }, { menu = false; openChat() })
                    DropdownMenuItem({ Text("会话提醒") }, { menu = false; leave { nav.go(Page("room-policy", roomId, room.str("type"))) } })
                    DropdownMenuItem({ Text("队员") }, { menu = false; roster = true })
                    DropdownMenuItem({ Text("我的队伍") }, { menu = false; leave { nav.go(Page("live", plan)) } })
                    DropdownMenuItem({ Text("队伍卡片") }, { menu = false; leave { nav.go(Page("cards", plan)) } })
                }
            }
        }
        Box(Modifier.align(Alignment.TopStart).statusBarsPadding().padding(top = 72.dp, start = 14.dp, end = 68.dp)) {
            androidx.compose.animation.AnimatedVisibility(comments, enter = fadeIn(), exit = fadeOut()) {
                LiveComments(chat, openChat, ::profile)
            }
        }
        Row(Modifier.align(Alignment.TopEnd).statusBarsPadding().padding(top = 72.dp, end = 14.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Column(horizontalAlignment = Alignment.End) {
                if (routes && routeFailed) FilledTonalButton({ reload++ }) { Text("重新加载") }
                if (positions.delayed || positions.revoked || !chat.online)
                    FilledTonalButton(retry) { Text("现场更新延迟 · 重试", fontSize = 13.sp) }
                if (duration > 0) expiry?.let { end ->
                    val seconds = Duration.between(now, end).seconds.coerceAtLeast(0)
                    FilledTonalButton({ duration = 0 }) {
                        Text("立即停止  %d:%02d".format(seconds / 60, seconds % 60), color = MaterialTheme.colorScheme.error)
                    }
                }
            }
            LiveMapControls(routes, locating, relocated, { layers = true }, { locate(0) },
                { relocated = false; setRoutes(!routes) }, { location = null; fit() })
        }
        Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().navigationBarsPadding().imePadding().padding(bottom = 4.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            if (notice.isNotBlank()) Surface(Modifier.align(Alignment.CenterHorizontally), shape = CircleShape) {
                Text(notice, Modifier.padding(horizontal = 12.dp, vertical = 6.dp), fontSize = 13.sp)
            }
            if (!composing) Box(Modifier.align(Alignment.End).padding(end = 11.dp)) {
                LiveMapRecordingButton(currentHike?.let { it.pauseReason != null }, preparing,
                    reference?.title.takeIf { routes }, currentHike != null || !routes || version == null || reference != null) {
                    prepare()
                }
            }
            AnimatedVisibility(!composing) {
                Surface(Modifier.fillMaxWidth().padding(horizontal = 14.dp),
                    color = MaterialTheme.colorScheme.surface.copy(.94f), shape = RoundedCornerShape(24.dp), shadowElevation = 2.dp) {
                    Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        Row(Modifier.fillMaxWidth().clickable { roster = true }, verticalAlignment = Alignment.CenterVertically) {
                            Text(title, Modifier.weight(1f), fontSize = 17.sp, fontWeight = FontWeight.SemiBold,
                                maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(if (people) "${teammates.size} 人共享位置" else "${team.rows("members").size} 人同行",
                                fontSize = 14.sp, color = secondary)
                            Icon(Icons.Outlined.ChevronRight, null, Modifier.size(18.dp), tint = secondary)
                        }
                        if (canShare) {
                            HorizontalDivider(color = secondary.copy(.22f))
                            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                                Column(Modifier.weight(1f)) {
                                    Text("共享我的位置", color = if (active) MaterialTheme.colorScheme.onSurface else secondary)
                                    if (!recordingHere) Text("开始本队徒步记录后可开启", fontSize = 12.sp, color = secondary)
                                }
                                Switch(duration > 0, { if (it) confirm = true else duration = 0 },
                                    enabled = active || duration > 0, colors = SwitchDefaults.colors(checkedTrackColor = pine))
                            }
                        }
                    }
                }
            }
            LiveComposer(chat, comments, { setComments(!comments) }, { composing = it }, openChat, retry,
                mention = mention, onMentionConsumed = { mention = null }, onPhotos = { hasPhotos = it })
        }
    }
    if (layers) LiveLayers(tile, setTile, true, people, setPeople, comments, setComments, false, {}, teamChannel = true) { layers = false }
    if (roster) TeamRoster(team.rows("members"), teammates, people, serverNow, { roster = false },
        { roster = false; center(it) }, { roster = false; profile(it) })
    selected?.let { peer ->
        ModalBottomSheet(onDismissRequest = { person = null }) {
            Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp).padding(bottom = 24.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(Modifier.clickable { person = null; profile(peer.author.str("id")) },
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Portrait(peer.pin.label, peer.pin.avatar.orEmpty(), look = peer.author.optJSONObject("avatar_look"))
                    Column {
                        Text(peer.pin.label, fontSize = 18.sp, fontWeight = FontWeight.Bold)
                        Text(peer.area, color = secondary)
                    }
                }
                if ("text" in caps) Primary("回复") { person = null; mention = peer.pin.label }
            }
        }
    }
    if (confirm && active) ModalBottomSheet(onDismissRequest = { confirm = false }) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 22.dp).padding(bottom = 18.dp),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Text("仅向当前队员共享精确位置", fontWeight = FontWeight.Bold)
            Text("队员可以查看你的坐标、方向和线路进度，约每分钟更新一次。离开地图或进入后台将停止共享。",
                fontSize = 14.sp, color = secondary)
            listOf(15, 60, 240).forEach { m ->
                TextButton({ confirm = false; locate(m) }, Modifier.fillMaxWidth()) {
                    Text(if (m == 15) "共享 15 分钟" else "共享 ${m / 60} 小时", color = pine)
                }
            }
            TextButton({ confirm = false }, Modifier.fillMaxWidth()) { Text("取消") }
        }
    }
    prepareError?.let { message ->
        AlertDialog(onDismissRequest = { prepareError = null }, title = { Text("无法准备徒步记录") },
            text = { Text(message) }, confirmButton = { TextButton({ prepare() }) { Text("重试") } },
            dismissButton = {
                Row {
                    if (routes && reference != null) TextButton({ prepare(true) }) { Text("自由记录") }
                    TextButton({ prepareError = null }) { Text("取消") }
                }
            })
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun TeamRoster(
    members: List<JSONObject>, teammates: List<TeamPosition>, showing: Boolean, now: Instant,
    close: () -> Unit, locate: (LatLon) -> Unit, profile: (String) -> Unit,
) {
    ModalBottomSheet(onDismissRequest = close) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 18.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("队员 · ${members.size} 人", Modifier.weight(1f), fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
            TextButton(close) { Text("完成", color = pine) }
        }
        LazyColumn(Modifier.fillMaxWidth().heightIn(min = 200.dp).navigationBarsPadding()) {
            items(members) { member ->
                val position = teammates.firstOrNull { it.author.str("id") == member.str("id") }
                Row(Modifier.padding(horizontal = 20.dp, vertical = 14.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f).clickable { profile(member.getString("id")) },
                        verticalArrangement = Arrangement.spacedBy(5.dp)) {
                        Text(member.str("name"), fontWeight = FontWeight.SemiBold, fontSize = 17.sp)
                        Text(position?.area ?: if (showing) "暂无可见位置" else "位置图层已隐藏", color = secondary, fontSize = 14.sp)
                        if (position != null) {
                            val age = Duration.between(position.sampled, now).seconds.coerceAtLeast(0)
                            Text(if (age < 60) "$age 秒前" else "${age/60} 分钟前", color = secondary, fontSize = 12.sp)
                        }
                    }
                    if (position != null) TextButton({ locate(position.pin.point) }) { Text("看地图", color = pine) }
                }
                HorizontalDivider(Modifier.padding(start = 20.dp), color = secondary.copy(.16f))
            }
        }
    }
}
