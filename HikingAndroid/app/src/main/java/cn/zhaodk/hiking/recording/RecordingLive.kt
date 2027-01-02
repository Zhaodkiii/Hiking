package cn.zhaodk.hiking.recording

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.*
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.*
import cn.zhaodk.hiking.explore.MapPin
import cn.zhaodk.hiking.social.*
import kotlinx.coroutines.*
import org.json.JSONObject

internal data class RecordRoom(
    val id: String,
    val name: String,
    val plan: String? = null,
    val distance: Double? = null,
    val destination: String? = null,
    val myId: String? = null,
)

internal fun recordingTeams(data: List<JSONObject>) =
    data.mapNotNull { row ->
        // Visibility controls discovery by strangers, not a member's own active team.
        val member = row.str("lifecycle") == "active" && validId(row.str("my_id"))
        if (
            row.str("lifecycle") == "ended" ||
                row.str("room_id").isBlank() ||
                row.str("plan_id").isBlank() ||
                (!member && (!row.optBoolean("map_enabled", true) ||
                    !row.optBoolean("map_visible", true)))
        )
            return@mapNotNull null
        RecordRoom(
            row.str("room_id"),
            row.str("title"),
            row.str("plan_id"),
            destination = row.str("destination_id").takeIf(::validId),
            myId = row.str("my_id").takeIf(::validId),
        )
    }

internal fun recordingComments(rows: List<JSONObject>, id: String, limit: Int): List<JSONObject> =
    rows
        .filter {
            it.str("room_id") == id &&
                it.str("kind") !in setOf("withdrawn", "revoked", "system") &&
                it.str("body").isNotBlank()
        }
        .takeLast(limit.coerceIn(0, 5))

internal fun visibleTeammates(rows: List<JSONObject>, now: Long) =
    rows.mapNotNull { row ->
        val expiry = instant(row.str("expires_at"))?.toEpochMilli() ?: return@mapNotNull null
        val pos = row.optJSONObject("point") ?: return@mapNotNull null
        val lat = pos.optDouble("lat")
        val lon = pos.optDouble("lon")
        if (
            expiry <= now ||
                lat !in -90.0..90.0 ||
                lon !in -180.0..180.0 ||
                row.str("session_id").isEmpty()
        )
            return@mapNotNull null
        MapPin(
            "live:" + row.str("session_id"),
            lat to lon,
            row.optJSONObject("author")?.str("name").orEmpty(),
            avatar = row.optJSONObject("author")?.str("avatar_url"),
        )
    }

@Stable
internal class RecordLive {
    var showNearby by mutableStateOf(true)
    var places by mutableStateOf(false)
    var teams by mutableStateOf(false)
    var editor by mutableStateOf(false)
    var expanded by mutableStateOf(true)
    val hidden = mutableSetOf<String>()
    var comments by mutableStateOf(true)
        private set
    var pendingPlan by mutableStateOf<String?>(null)
        private set
    var pendingComments = true
        private set

    fun restorePending(plan: String, visible: Boolean) {
        pendingPlan = plan.takeIf(::validId)
        pendingComments = visible
    }
    val canDiscover get() = !manual && !editor && !places && !teams && sharing == 0
    val disabled get() = manual && current == null && pendingPlan == null
    var current by mutableStateOf<RecordRoom?>(null)
    var manual by mutableStateOf(false)
    var directory by mutableStateOf<List<RecordRoom>>(emptyList())
    var pins by mutableStateOf<List<MapPin>>(emptyList())
    var notice by mutableStateOf("")
    var delayed by mutableStateOf(false)
    var sharing by mutableIntStateOf(0)
    var status by mutableStateOf("")
    var avatar by mutableStateOf(false)

    fun setCommentsVisible(visible: Boolean) {
        current?.id?.let { if (visible) hidden.remove(it) else hidden.add(it) }
        comments = visible
        if (visible) expanded = true
    }

    // Called only when a start request has actually produced a new running activity.
    // A channel carries intent, never a location session, a draft, or a sharing permission.
    fun bind(entry: MapRecordingEntry?, hike: Hike) {
        if (entry == null || entry.owner.isBlank() || entry.owner != hike.owner ||
            hike.pauseReason != null || hike.complete || !canDiscover || current != null ||
            entry.planId != hike.planId
        ) return
        val plan = entry.planId
        if (plan != null) {
            if (!validId(plan)) return
            manual = true
            pendingPlan = plan
            pendingComments = entry.comments
        } else if (validId(entry.roomId)) {
            select(RecordRoom(entry.roomId, entry.roomName, destination = entry.destinationId))
            setCommentsVisible(entry.comments)
        }
    }

    fun resolveTeams(teams: List<RecordRoom>, planId: String?) {
        directory = teams
        val pending = pendingPlan
        if (pending != null) {
            val match = teams.firstOrNull { it.plan == pending }
            select(match)
            if (match != null) setCommentsVisible(pendingComments)
            else notice = tr("队伍已不可用，记录继续", "Team unavailable. Still recording.")
            return
        }
        if (current?.plan != null) {
            val match = teams.firstOrNull { it.id == current?.id && it.plan == current?.plan }
            if (match == null) select(null) else current = match
        }
        if (canDiscover && current == null) {
            val preferred = teams.firstOrNull { it.plan == planId } ?: teams.firstOrNull()
            if (preferred != null) select(preferred, automatic = true)
        }
    }

    fun select(next: RecordRoom?, automatic: Boolean = false) {
        if (next?.id != current?.id) {
            sharing = 0
            avatar = false
            status = ""
        }
        manual = !automatic
        pendingPlan = null
        current = next
        comments = next == null || next.id !in hidden
        editor = false
        teams = false
        places = false
        pins = emptyList()
        delayed = false
        expanded = true
    }
}

/**
 * Preserve channel choices across full chat and rotations. Live positions and share grants never
 * restore.
 */
@Composable
internal fun rememberRecordingChannel(hike: Hike?, entry: MapRecordingEntry?): RecordLive {
    val hikeId = hike?.id
    val saver =
        remember(hikeId) {
            listSaver<RecordLive, String>(
                save = {
                    listOf(
                        hikeId.orEmpty(),
                        it.manual.toString(),
                        it.comments.toString(),
                        it.expanded.toString(),
                        it.current?.id.orEmpty(),
                        it.current?.name.orEmpty(),
                        it.current?.plan.orEmpty(),
                        it.current?.destination.orEmpty(),
                        it.hidden.joinToString(","),
                        it.pendingPlan.orEmpty(),
                        it.pendingComments.toString(),
                        it.showNearby.toString(),
                    )
                },
                restore = { saved ->
                    if (saved.size != 12 || saved.first() != hikeId) null
                    else
                        RecordLive().apply {
                            manual = saved[1].toBoolean()
                            hidden.addAll(saved[8].split(",").filter(::validId))
                            restorePending(saved[9], saved[10].toBoolean())
                            showNearby = saved[11].toBoolean()
                            current =
                                if (saved[4].isEmpty()) null
                                else RecordRoom(
                                    saved[4], saved[5], saved[6].ifEmpty { null },
                                    destination = saved[7].ifEmpty { null },
                                )
                            setCommentsVisible(saved[2].toBoolean())
                            expanded = saved[3].toBoolean()
                        }
                },
            )
        }
    return rememberSaveable(hikeId, saver = saver) {
        RecordLive().apply { if (hike != null) bind(entry, hike) }
    }
}

@Composable
internal fun RecordingChannels(
    live: RecordLive,
    hike: Hike,
    fix: Fix?,
    quick: QuickChat,
    now: Long,
    onTeam: () -> Unit,
    onRoom: (String) -> Unit,
    onChat: () -> Unit,
    nearbyStatus: String,
    focus: (MapPin) -> Unit,
) {
    val authorized = hike.owner.isNotBlank() && !Api.guest && hike.owner == Api.userId
    val room = live.current
    val plan = room?.plan
    val data = quick.room
    LaunchedEffect(data, room) {
        if (data == null || room == null) return@LaunchedEffect
        // Never redirect a stale location or message into a different destination or plan.
        val valid = data.str("room_id") == room.id && if (plan != null) {
            data.str("type") == "team" && data.optJSONObject("team")?.str("plan_id") == plan
        } else {
            data.str("type") == "destination" &&
                (room.destination == null || room.destination == data.str("destination_id"))
        }
        if (!valid) {
            live.select(null)
            live.notice = tr("现场连接已中断，重新进入", "Connection lost. Reopen live map.")
        } else {
            if (plan != null && authorized && !data.optBoolean("team_ended")) {
                teamAttendance.enter(hike, plan)
            }
            if (data.str("title").isNotBlank() && room.name != data.str("title")) {
                live.current = room.copy(name = data.str("title"))
            }
        }
    }
    LaunchedEffect(hike.id, authorized, live.teams) {
        if (!authorized) return@LaunchedEffect
        withContext(AccountScope(hike.owner)) {
            while (isActive) {
                try {
                    val teams = recordingTeams(Api.get(CHAT + "plan-live/").rows())
                    live.notice = ""
                    live.resolveTeams(teams, hike.planId)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    live.notice = tr("队伍更新延迟，记录继续", "Team update delayed. Still recording.")
                }
                delay(30_000)
            }
        }
    }
    val caps = data?.options("capabilities").orEmpty()
    val showPositions = authorized && (if (plan != null) "team_live" in caps else "avatar" in caps)
    val canShare = showPositions || (authorized && plan == null && "presence" in caps)
    val context = LocalContext.current
    DiscoverPlaceChannel(live, context, hike, fix, authorized)
    val team = data?.optJSONObject("team")
    var ask by remember(room?.id) { mutableIntStateOf(0) }
    var avatar by remember(room?.id) { mutableStateOf(false) }
    val revision = Triple(data?.optInt("visibility_revision"), data?.optInt("revision"),
        team?.optInt("member_revision"))
    val boundaryRevision = data?.optInt("boundary_revision")
    DisposableEffect(room?.id, revision, boundaryRevision) {
        onDispose {
            live.sharing = 0
            live.avatar = false
            live.pins = emptyList()
        }
    }
    LaunchedEffect(live.sharing, canShare, room?.id, revision, boundaryRevision) {
        val minutes = live.sharing
        if (
            minutes <= 0 ||
                !canShare ||
                data == null ||
                (plan != null && team?.str("plan_id") != plan)
        ) {
            live.sharing = 0
            return@LaunchedEffect
        }
        try {
            withContext(AccountScope(hike.owner)) {
                if (plan != null && team != null)
                    share(
                        context.applicationContext, team, minutes,
                        route = {
                            Recorder.state.value.hike?.takeIf {
                                it.id == hike.id && it.referenceVersionId == team.str("route_version_id")
                            }?.reference?.lines().orEmpty()
                        },
                        authorized = {
                            val activity = Recorder.state.value.hike
                            activity?.id == hike.id && activity.pauseReason == null &&
                                live.sharing == minutes && live.current?.id == room.id &&
                                Api.userId == hike.owner
                        },
                    ) { live.status = it }
                else
                    placeSharing(context.applicationContext, data, minutes, live.avatar) {
                        live.status = it
                    }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            live.status = e.message ?: tr("共享已停止", "Sharing stopped")
        } finally {
            if (live.sharing == minutes) live.sharing = 0
        }
    }
    if (ask > 0 && canShare && room != null)
        AlertDialog(
            onDismissRequest = { ask = 0 },
            title = { Text(tr("共享我的位置", "Share my location")) },
            text = {
                val target =
                    when {
                        plan != null ->
                            tr(
                                "向「${room.name}」队友共享精确位置",
                                "Share precise location with ${room.name}",
                            )
                        avatar ->
                            tr(
                                "在「${room.name}」公开显示头像和精确位置",
                                "Display your avatar and precise location at ${room.name}",
                            )
                        else ->
                            tr(
                                "在「${room.name}」仅参与匿名区域统计",
                                "Send an anonymous area count to ${room.name}",
                            )
                    }
                Text(
                    target +
                        tr(
                            "，最长 $ask 分钟。暂停、切换频道、退出记录地图或应用进入后台时停止。",
                            " for up to $ask min. Stops on pause, channel change or exit.",
                        )
                )
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        if (context.allowed(android.Manifest.permission.ACCESS_FINE_LOCATION)) {
                            live.avatar = avatar
                            live.sharing = ask
                        } else live.status = tr("请先开启精确定位", "Allow precise location first")
                        ask = 0
                    }
                ) {
                    Text(tr("确认共享", "Share"))
                }
            },
            dismissButton = { TextButton(onClick = { ask = 0 }) { Text(tr("取消", "Cancel")) } },
        )
    val teamPositions = monitorTeam(
        hike.owner, room?.id.orEmpty(), plan.orEmpty(), team?.optInt("member_revision", -1) ?: -1,
        enabled = plan != null && showPositions, retry = 0,
    )
    var positions by
        remember(room?.id, showPositions, revision, boundaryRevision) { mutableStateOf<List<JSONObject>>(emptyList()) }
    LaunchedEffect(room?.id, showPositions, revision, boundaryRevision) {
        if (!showPositions || room == null || plan != null) return@LaunchedEffect
        withContext(AccountScope(hike.owner)) {
            val events = PositionAccumulator(room.id, false)
            val socket = launch {
                observe(room.id, positionsOnly = true) { event ->
                    events.frame(event)?.let { positions = it }
                    if (events.revoked) {
                        positions = emptyList()
                        live.select(null)
                        cancel()
                    }
                }
            }
            try {
                while (isActive && !events.revoked) {
                    try {
                        val page = Api.get(CHAT + "rooms/${room.id}/avatar-shares/")
                        events.snapshot(page)?.let { positions = it }
                        live.delayed = false
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        if (e is ApiError && e.status in listOf(401, 403, 404)) {
                            positions = emptyList()
                            live.select(null)
                            break
                        }
                        live.delayed = true
                    }
                    delay(15_000)
                }
            } finally {
                socket.cancel()
            }
        }
    }
    LaunchedEffect(teamPositions.revoked, teamPositions.delayed, room?.id) {
        if (plan == null) return@LaunchedEffect
        if (teamPositions.revoked) live.select(null)
        else live.delayed = teamPositions.delayed
    }
    LaunchedEffect(teamPositions.rows, positions, now, room) {
        if (plan == null) {
            live.pins = visibleTeammates(positions, now)
        } else {
            val members = team?.rows("members").orEmpty().map { it.str("id") }.toSet()
            val teamNow = java.time.Instant.ofEpochMilli(now + teamPositions.offset)
            live.pins = teamPositions.rows.mapNotNull { row ->
                val point = teamPosition(row, teamNow, fix) ?: return@mapNotNull null
                val author = point.author.str("id")
                if (author !in members || author == room.myId) return@mapNotNull null
                point.pin.copy(id = "live:" + point.pin.id)
            }
        }
    }
    DisposableEffect(Unit) {
        onDispose {
            live.pins = emptyList()
            live.editor = false
            live.sharing = 0
        }
    }
    if (live.places || live.teams) {
        val places = live.places
        var search by remember { mutableStateOf("") }
        var results by remember { mutableStateOf<List<RecordRoom>>(emptyList()) }
        var loading by remember { mutableStateOf(false) }
        var error by remember { mutableStateOf("") }
        fun close() {
            live.places = false
            live.teams = false
        }
        LaunchedEffect(places) {
            if (!places || !authorized) return@LaunchedEffect
            loading = true
            try {
                publicPlaces { batch ->
                    results =
                        (results + batch.mapNotNull { it.roomOption(fix) })
                            .distinctBy { it.id }
                            .sortedBy { it.distance ?: Double.MAX_VALUE }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = tr("无法获取地点，请稍后再试", "Could not load destinations")
            } finally {
                loading = false
            }
        }
        RecSheet(if (places) tr("附近地点", "Nearby destinations") else tr("队伍", "Teams"), ::close) {
            if (!authorized) {
                Text(
                    tr(
                        "请先登录再加入互动。记录和跟线可继续使用。",
                        "Sign in to chat. Recording and route guidance stay available.",
                    )
                )
                RecPill(tr("登录", "Sign in"), Modifier.fillMaxWidth()) {
                    close()
                    onChat()
                }
                return@RecSheet
            }
            if (room != null) {
                RecRow(Icons.Outlined.Forum, room.name, tr("完整群聊", "Open group chat")) {
                    close()
                    onRoom(room.id)
                }
                RecRow(
                    Icons.Default.ChatBubbleOutline,
                    tr("显示弹幕", "Show comments"),
                    checked = live.comments,
                ) {
                    live.setCommentsVisible(!live.comments)
                }
                RecRow(Icons.Default.Close, tr("关闭互动", "Turn off interactions"), color = RedStop) {
                    live.select(null)
                }
            }
            if (!places) {
                RecRow(Icons.Outlined.Groups, tr("我的队伍与计划", "Teams and plans")) {
                    close()
                    onTeam()
                }
                if (!live.disabled) {
                    RecSwitch(tr("显示附近队伍", "Show nearby teams"), live.showNearby) { live.showNearby = it }
                    if (live.showNearby) Text(nearbyStatus, color = Muted, fontSize = 13.sp)
                }
                if (live.notice.isNotEmpty()) Text(live.notice, color = Muted)
                if (showPositions && plan != null) {
                    if (live.status.isNotBlank()) Text(live.status, color = Muted)
                    if (live.sharing > 0)
                        RecRow(
                            Icons.Default.LocationOff,
                            tr("停止共享", "Stop sharing"),
                            color = RedStop,
                        ) {
                            live.sharing = 0
                            live.status = ""
                        }
                    else {
                        Text(tr("共享我的位置", "Share my location"), fontWeight = FontWeight.Bold)
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            listOf(15, 60, 240).forEach { duration ->
                                OutlinedButton(onClick = { ask = duration }) {
                                    Text(
                                        if (duration == 15) tr("15 分钟", "15 min")
                                        else tr("${duration/60} 小时", "${duration/60} h")
                                    )
                                }
                            }
                        }
                    }
                    Text(
                        tr("正在共享的队友", "Live teammates") + " · ${live.pins.size}",
                        fontWeight = FontWeight.Bold,
                    )
                    live.pins.forEach { pin ->
                        RecRow(
                            Icons.Outlined.MyLocation,
                            pin.label,
                            tr("在地图上查看", "Locate on map"),
                        ) {
                            close()
                            focus(pin)
                        }
                    }
                }
            } else {
                if (canShare && plan == null && room != null) {
                    if (live.status.isNotBlank()) Text(live.status, color = Muted)
                    if (live.sharing > 0)
                        RecRow(
                            Icons.Default.LocationOff,
                            tr("停止共享", "Stop sharing"),
                            color = RedStop,
                        ) {
                            live.sharing = 0
                            live.status = ""
                        }
                    else {
                        if ("presence" in caps)
                            RecRow(
                                Icons.Default.People,
                                tr("匿名参与人数统计", "Anonymous presence"),
                                tr("15 分钟", "15 min"),
                            ) {
                                avatar = false
                                ask = 15
                            }
                        if ("avatar" in caps)
                            RecRow(
                                Icons.Default.MyLocation,
                                tr("共享头像位置", "Share avatar location"),
                                tr("15 分钟", "15 min"),
                            ) {
                                avatar = true
                                ask = 15
                            }
                    }
                    live.pins.forEach { pin ->
                        RecRow(Icons.Default.Place, pin.label, tr("在地图上查看", "Show on map")) {
                            close()
                            focus(pin)
                        }
                    }
                }
                OutlinedTextField(
                    search,
                    { search = it },
                    Modifier.fillMaxWidth(),
                    singleLine = true,
                    placeholder = { Text(tr("搜索地点", "Search destinations")) },
                )
                if (loading) LinearProgressIndicator(Modifier.fillMaxWidth())
                if (error.isNotBlank()) Text(error, color = RedStop)
            }
            val rows =
                if (places) results.filter { it.name.contains(search.trim(), true) }
                else live.directory
            if (rows.isEmpty() && !loading)
                Text(
                    if (places) tr("暂无可加入的地点", "No destinations")
                    else tr("暂无进行中的队伍", "No active teams"),
                    color = Muted,
                )
            rows.take(60).forEach { option ->
                val label =
                    option.distance
                        ?.let { if (it < 1000) "${it.toInt()} m" else "%.1f km".format(it / 1000) }
                        .orEmpty()
                RecRow(
                    if (places) Icons.Outlined.Place else Icons.Outlined.People,
                    option.name,
                    label,
                    checked = room?.id == option.id,
                ) {
                    live.select(option)
                }
            }
        }
    }
}

@Composable
internal fun RecordingChannelButton(live: RecordLive, team: Boolean) {
    val current = live.current
    val selected = current != null && (current.plan != null) == team
    val label = if (team) tr("队伍", "Team") else tr("地点", "Location")
    val active = Pine
    Box {
        Box(
            Modifier.size(44.dp).clip(CircleShape).background(Frost.copy(.89f))
                .border(.5.dp, Color.Black.copy(.13f), CircleShape)
                .testTag(if (team) "recording.channel.teamMenu" else "recording.channel.placeMenu")
                .semantics {
                    contentDescription = label
                    if (selected) stateDescription = current?.name.orEmpty()
                }
                .clickable {
                    live.editor = false
                    if (team) live.teams = true else live.places = true
                },
            contentAlignment = Alignment.Center,
        ) {
            if (team) {
                Icon(if (selected) Icons.Default.People else Icons.Outlined.People,
                    null, Modifier.size(26.dp), tint = active)
            } else {
                Canvas(Modifier.size(20.dp)) {
                    if (selected) drawCircle(active)
                    else drawCircle(active, size.width / 2 - .9.dp.toPx(), style = Stroke(1.8.dp.toPx()))
                    val tint = if (selected) Color.White else active
                    val head = Offset(center.x, center.y - 3.dp.toPx())
                    drawCircle(tint, 2.6.dp.toPx(), head)
                    drawLine(tint, head, Offset(center.x, center.y + 5.dp.toPx()), 1.6.dp.toPx())
                }
            }
        }
        if (selected && live.sharing > 0)
            Icon(Icons.Default.NearMe, tr("位置共享已开", "Sharing location"),
                Modifier.align(Alignment.BottomEnd).size(18.dp).background(active, CircleShape).padding(3.dp),
                tint = Color.White)
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun RecordingChatShortcut(
    live: RecordLive,
    chat: QuickChat,
    onRoom: (String) -> Unit,
) {
    val room = live.current ?: return
    var menu by remember(room.id) { mutableStateOf(false) }
    Box {
        Box(
            Modifier.size(44.dp).testTag("recording.chat").clip(CircleShape).background(Frost.copy(.88f))
                .border(.5.dp, Color.Black.copy(.1f), CircleShape)
                .combinedClickable(onLongClick = { menu = true }) { live.editor = true },
            contentAlignment = Alignment.Center,
        ) {
            Icon(Icons.Outlined.ChatBubbleOutline, tr("发到", "Send to ") + room.name, Modifier.size(22.dp))
            if (chat.unreadCount > 0)
                Spacer(Modifier.align(Alignment.TopEnd).padding(6.dp).size(9.dp).background(RedStop, CircleShape))
        }
        DropdownMenu(menu, { menu = false }) {
            DropdownMenuItem(
                text = { Text(tr("完整群聊", "Open group chat")) },
                onClick = { menu = false; onRoom(room.id) },
                leadingIcon = { Icon(Icons.Outlined.Forum, null) },
            )
            DropdownMenuItem(
                text = { Text(tr("显示弹幕", "Show comments")) },
                onClick = { live.setCommentsVisible(!live.comments); menu = false },
                leadingIcon = { if (live.comments) Icon(Icons.Default.Check, null) },
            )
        }
    }
}

@Composable
internal fun RecordingChatInput(
    live: RecordLive,
    chat: QuickChat,
    onRoom: (String) -> Unit,
    retry: () -> Unit,
) {
    val room = live.current ?: return
    var hadFocus by remember(room.id) { mutableStateOf(false) }
    BackHandler(live.editor) { live.editor = false }
    cn.zhaodk.hiking.explore.LiveComposer(
        chat = chat,
        enabled = live.comments,
        toggle = { live.setCommentsVisible(!live.comments) },
        focus = { focused ->
            if (focused) hadFocus = true
            else if (hadFocus) live.editor = false
        },
        full = {
            live.editor = false
            onRoom(room.id)
        },
        retry = retry,
        recording = true,
    )
}
