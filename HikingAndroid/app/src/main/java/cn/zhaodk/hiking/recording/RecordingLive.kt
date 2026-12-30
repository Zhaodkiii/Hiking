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
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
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
)

internal fun recordingTeams(data: List<JSONObject>) =
    data.mapNotNull { row ->
        if (
            row.str("lifecycle") == "ended" ||
                row.str("room_id").isBlank() ||
                row.str("plan_id").isBlank() ||
                !row.optBoolean("map_enabled", true) ||
                !row.optBoolean("map_visible", true)
        )
            return@mapNotNull null
        RecordRoom(row.str("room_id"), row.str("title"), row.str("plan_id"))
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
        )
    }

@Stable
internal class RecordLive {
    var places by mutableStateOf(false)
    var teams by mutableStateOf(false)
    var editor by mutableStateOf(false)
    var expanded by mutableStateOf(true)
    var comments by mutableStateOf(true)
    var current by mutableStateOf<RecordRoom?>(null)
    var manual by mutableStateOf(false)
    var directory by mutableStateOf<List<RecordRoom>>(emptyList())
    var pins by mutableStateOf<List<MapPin>>(emptyList())
    var notice by mutableStateOf("")
    var delayed by mutableStateOf(false)
    var sharing by mutableIntStateOf(0)
    var status by mutableStateOf("")
    var avatar by mutableStateOf(false)

    fun select(next: RecordRoom?) {
        if (next?.id != current?.id) {
            sharing = 0
            status = ""
        }
        manual = true
        current = next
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
internal fun rememberRecordingChannel(hikeId: String?): RecordLive {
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
                    )
                },
                restore = { saved ->
                    if (saved.size != 7 || saved.first() != hikeId) null
                    else
                        RecordLive().apply {
                            manual = saved[1].toBoolean()
                            comments = saved[2].toBoolean()
                            expanded = saved[3].toBoolean()
                            current =
                                if (saved[4].isEmpty()) null
                                else RecordRoom(saved[4], saved[5], saved[6].ifEmpty { null })
                        }
                },
            )
        }
    return rememberSaveable(hikeId, saver = saver) { RecordLive() }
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
    focus: (MapPin) -> Unit,
) {
    val authorized = hike.owner.isNotBlank() && !Api.guest && hike.owner == Api.userId
    val room = live.current
    val plan = room?.plan
    val data = quick.room
    LaunchedEffect(hike.id, authorized, live.teams) {
        if (!authorized) return@LaunchedEffect
        withContext(AccountScope(hike.owner)) {
            while (isActive) {
                try {
                    val teams = recordingTeams(Api.get(CHAT + "plan-live/").rows())
                    live.directory = teams
                    if (!live.manual && live.current == null && !live.editor)
                        live.current =
                            teams.firstOrNull { it.plan == hike.planId } ?: teams.firstOrNull()
                    if (live.current?.plan != null && teams.none { it.id == live.current?.id })
                        live.select(null)
                    live.notice = ""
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
    LaunchedEffect(live.sharing, canShare, room?.id) {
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
                    share(context.applicationContext, team, minutes) { live.status = it }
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
    var positions by
        remember(room?.id, showPositions) { mutableStateOf<List<JSONObject>>(emptyList()) }
    LaunchedEffect(room?.id, showPositions) {
        if (!showPositions || room == null) return@LaunchedEffect
        withContext(AccountScope(hike.owner)) {
            val events = PositionAccumulator(room.id, plan != null)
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
                        val page =
                            Api.get(
                                CHAT +
                                    if (plan != null) "teams/$plan/positions/"
                                    else "rooms/${room.id}/avatar-shares/"
                            )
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
    LaunchedEffect(positions, now, room?.id) { live.pins = visibleTeammates(positions, now) }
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
                    live.comments = !live.comments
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
internal fun LiveComments(live: RecordLive, chat: QuickChat, limit: Int, onOpen: (String) -> Unit) {
    val room = live.current ?: return
    if (!live.comments || limit <= 0) return
    val messages = recordingComments(chat.messages, room.id, limit)
    if (messages.isEmpty()) return
    Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
        if (!live.editor)
            Row(
                Modifier.clip(CircleShape)
                    .background(Frost)
                    .clickable { live.expanded = !live.expanded }
                    .height(31.dp)
                    .padding(horizontal = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    tr("弹幕", "Comments"),
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 13.sp,
                    color = Ink,
                )
                Icon(
                    if (live.expanded) Icons.Default.KeyboardArrowUp
                    else Icons.Default.KeyboardArrowDown,
                    null,
                    Modifier.size(18.dp),
                    tint = Ink,
                )
            }
        if (live.expanded || live.editor)
            messages.forEach { message ->
                val author =
                    if (message.optBoolean("mine")) tr("我", "Me")
                    else
                        message.optJSONObject("author")?.str("name").orEmpty().ifBlank {
                            tr("徒友", "Hiker")
                        }
                Row(
                    Modifier.clip(CircleShape)
                        .background(Color.Black.copy(.73f))
                        .clickable { onOpen(room.id) }
                        .heightIn(min = 29.dp)
                        .padding(start = 7.dp, end = 12.dp, top = 4.dp, bottom = 4.dp),
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Box(
                        Modifier.size(20.dp).background(Pine, CircleShape),
                        contentAlignment = Alignment.Center,
                    ) {
                        Text(author.take(1), fontSize = 11.sp, color = Color.White)
                    }
                    Text(
                        author.take(7) + "：",
                        fontSize = 14.sp,
                        color = Color(0xff99f6cf),
                        fontWeight = FontWeight.SemiBold,
                    )
                    Text(
                        message.str("body"),
                        maxLines = 1,
                        fontSize = 14.sp,
                        overflow = TextOverflow.Ellipsis,
                        color = Color.White,
                    )
                }
            }
    }
}

@Composable
internal fun RecordingChatInput(
    live: RecordLive,
    chat: QuickChat,
    onRoom: (String) -> Unit,
    modifier: Modifier,
) {
    val room = live.current ?: return
    val focus = remember { FocusRequester() }
    var text by remember(room.id) { mutableStateOf("") }
    BackHandler { live.editor = false }
    LaunchedEffect(room.id) { focus.requestFocus() }
    Column(
        modifier.imePadding().navigationBarsPadding().padding(horizontal = 15.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        chat.error?.let {
            Text(
                it,
                Modifier.background(Frost, RoundedCornerShape(18.dp)).padding(9.dp),
                color = RedStop,
            )
        }
        Row(
            Modifier.fillMaxWidth().background(Frost, CircleShape).padding(start = 14.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                tr("发到", "Send to ") + room.name,
                Modifier.weight(1f),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                fontWeight = FontWeight.Bold,
            )
            IconButton({ live.comments = !live.comments }) {
                Text(tr("弹", "Live"), color = if (live.comments) Pine else Muted)
            }
            IconButton({
                live.editor = false
                onRoom(room.id)
            }) {
                Icon(Icons.Outlined.Forum, tr("完整群聊", "Open group chat"))
            }
            IconButton({ live.editor = false }) {
                Icon(Icons.Default.Close, tr("关闭输入", "Close input"))
            }
        }
        Row(
            Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            RecTool(Icons.Default.Add, tr("更多消息类型", "More message types")) {
                live.editor = false
                onRoom(room.id)
            }
            OutlinedTextField(
                text,
                { text = it.take(500) },
                Modifier.weight(1f)
                    .focusRequester(focus)
                    .background(Frost, RoundedCornerShape(24.dp)),
                placeholder = { Text(tr("发到", "Send to ") + room.name, maxLines = 1) },
                shape = RoundedCornerShape(24.dp),
                maxLines = 4,
                readOnly = chat.sending,
            )
            val enabled = !chat.sending && text.isNotBlank() && chat.room != null
            RecTool(
                Icons.Default.ArrowUpward,
                tr("发送", "Send"),
                Color.White,
                if (enabled) Pine else Muted,
            ) {
                if (enabled)
                    chat.send(text) {
                        text = ""
                        live.expanded = true
                    }
            }
        }
    }
}
