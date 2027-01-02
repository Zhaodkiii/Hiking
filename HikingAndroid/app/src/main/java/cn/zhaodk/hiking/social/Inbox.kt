package cn.zhaodk.hiking.social

import android.net.Uri
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.tr
import cn.zhaodk.hiking.explore.MapFocus
import cn.zhaodk.hiking.explore.MapPin
import cn.zhaodk.hiking.explore.MapViewport
import cn.zhaodk.hiking.explore.TrailMap
import java.time.*
import kotlinx.coroutines.*
import org.json.JSONObject

@Composable
internal fun Inbox(nav: Navigation, requests: Boolean) {
    val filters =
        linkedMapOf(
            "all" to tr("全部", "All"),
            "unread" to tr("未读", "Unread"),
            "destination" to tr("地点", "Places"),
            "team" to tr("队伍", "Teams"),
            "direct" to tr("私聊", "Direct"),
        )
    var menu by remember { mutableStateOf(false) }
    var filter by remember { mutableStateOf(false) }
    var search by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    var selected by remember { mutableStateOf("all") }
    var page by remember { mutableStateOf<List<JSONObject>?>(null) }
    var services by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var cursor by remember { mutableStateOf("") }
    var disabled by remember { mutableStateOf(false) }
    var requestCount by remember { mutableIntStateOf(0) }
    val load = task()
    val user = Api.userId?.takeUnless { Api.guest }
    val context = LocalContext.current
    val recent = remember(user) { RecentChats(context, user) }
    val prefs = context.getSharedPreferences("chat-drafts-" + Api.baseUrl.hashCode(), 0)
    suspend fun fetch(more: Boolean = false) {
        if (user == null) return
        val url =
            CHAT +
                "inbox/?limit=50&folder=" +
                (if (requests) "requests" else "main") +
                (if (more) "&cursor=" + Uri.encode(cursor) else "")
        val data =
            try {
                Api.get(url)
            } catch (e: cn.zhaodk.hiking.core.ApiError) {
                if (e.code == "IM_DISABLED" || e.message == "IM_DISABLED") {
                    if (!requests) cn.zhaodk.hiking.updateChatBadge(user, 0)
                    disabled = true
                    return
                }
                if (e.status in listOf(401, 403, 404)) {
                    recent.clear()
                    page = null
                    services = emptyList()
                }
                throw e
            } catch (e: java.io.IOException) {
                if (page == null && !requests) page = recent.read()
                throw e
            }
        disabled = false
        if (!more && !requests) {
            if (data.has("badge"))
                cn.zhaodk.hiking.updateChatBadge(user, data.getInt("badge").coerceAtLeast(0))
            recent.write(data.rows())
        }
        page =
            ((if (more) page.orEmpty() else emptyList()) + data.rows()).distinctBy {
                it.str("room_id")
            }
        cursor = data.str("next_cursor")
        requestCount = data.optInt("request_unread")
        if (!more && !requests) {
            val extras = Api.get(CHAT + "inbox/services/")
            val plan = extras.optJSONObject("plan")
            val center =
                try {
                    noticeService(
                        Api.post("notifications/sync/", obj("mode" to "bootstrap")),
                        plan?.optInt("unread") ?: 0,
                    )
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    services.find { it.str("kind") == "center" }
                }
            services = listOfNotNull(plan, extras.optJSONObject("outing"), center)
        }
    }
    LaunchedEffect(user) {
        if (user != null) {
            load.run { fetch() }
        }
    }
    load.resync(user != null && !disabled) { fetch() }
    LaunchedEffect(user, page != null, disabled) {
        if (user != null && page != null && !disabled) {
            observe { frame ->
                if (!load.busy) {
                    delay(if (frame.str("type") == "ready") 300L else 150L)
                    load.run { fetch() }
                }
            }
        }
    }
    Column {
        Bar(
            if (requests) tr("陌生人消息", "Requests") else tr("消息", "Messages"),
            if (requests) nav::back else null,
            leading = {
                if (!requests && user != null)
                    Box {
                        IconButton(
                            { filter = true },
                            Modifier.padding(start = 8.dp)
                                .size(44.dp)
                                .border(.7.dp, secondary.copy(alpha = .16f), CircleShape),
                        ) {
                            Icon(
                                Icons.Outlined.FilterList,
                                tr("筛选", "Filter"),
                                tint = if (selected == "all") LocalContentColor.current else iosBlue,
                            )
                        }
                        DropdownMenu(filter, { filter = false }) {
                            filters.forEach { (key, title) ->
                                DropdownMenuItem(
                                    text = { Text(title) },
                                    onClick = {
                                        selected = key
                                        filter = false
                                    },
                                    trailingIcon = {
                                        if (selected == key) Icon(Icons.Outlined.Check, null)
                                    },
                                )
                            }
                        }
                    }
            },
        ) {
            if (user != null)
                Row(
                    Modifier.padding(end = 8.dp)
                        .height(44.dp)
                        .border(.7.dp, secondary.copy(alpha = .16f), CircleShape)
                ) {
                    IconButton({
                        search = !search
                        query = ""
                    }) {
                        Icon(Icons.Outlined.Search, tr("搜索", "Search"))
                    }
                    Box {
                        IconButton({ menu = true }) {
                            Box {
                                Icon(Icons.Outlined.Add, tr("消息菜单", "Message menu"))
                                if (requestCount > 0)
                                    Box(
                                        Modifier.align(Alignment.TopEnd)
                                            .size(8.dp)
                                            .background(Color.Red, CircleShape)
                                    )
                            }
                        }
                        DropdownMenu(menu, { menu = false }) {
                            val choices =
                                listOf(
                                    "contacts" to tr("联系人", "Contacts"),
                                    "discover" to tr("寻找地点聊天室", "Find destination chats"),
                                    "requests" to
                                        (tr("陌生人消息", "Requests") +
                                            if (requestCount > 0) " ($requestCount)" else ""),
                                    "notifications" to tr("通知中心", "Notifications"),
                                    "notices" to tr("行程通知", "Trip notices"),
                                    "outings" to tr("同行邀请", "Invitations"),
                                    "saved" to tr("收藏", "Saved"),
                                    "notice-settings" to tr("消息通知", "Notifications settings"),
                                    "privacy" to tr("隐私与举报", "Privacy & reports"),
                                )
                            choices.forEachIndexed { i, (kind, label) ->
                                if (i == 3) HorizontalDivider()
                                DropdownMenuItem(
                                    text = { Text(label) },
                                    onClick = {
                                        menu = false
                                        nav.open(kind)
                                    },
                                )
                            }
                        }
                    }
                }
        }
        if (user == null) {
            SignedOut(nav)
            return@Column
        }
        if (disabled) {
            Column(Modifier.fillMaxWidth().padding(horizontal = 18.dp)) {
                Link("通知中心") { nav.open("notifications") }
                Link("同行邀请") { nav.open("outings") }
                Link("隐私与举报") { nav.open("privacy") }
                Link("行程通知") { nav.open("notices") }
                Empty("聊天服务暂未开放", "已暂停自动连接，服务恢复后可手动重试。") {
                    ChatPrimary("重新连接") { load.launch { fetch() } }
                }
            }
            return@Column
        }
        if (search)
            OutlinedTextField(
                query,
                { query = it },
                Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                placeholder = { Text(tr("搜索会话", "Search chats")) },
                singleLine = true,
                trailingIcon = {
                    IconButton({
                        search = false
                        query = ""
                    }) {
                        Icon(Icons.Outlined.Close, tr("取消", "Cancel"))
                    }
                },
            )
        val results =
            (page.orEmpty() + (if (selected == "all" && !search) services else emptyList()))
                .filter {
                    val draft = prefs.getString("$user/" + it.str("room_id"), "").orEmpty()
                    (selected == "all" ||
                        (selected == "unread" && it.optInt("unread") > 0) ||
                        selected == it.str("type")) &&
                        (!search ||
                            query.isNotBlank() &&
                                listOf(it.str("title"), it.str("preview"), draft).any { part ->
                                    part.contains(query.trim(), true)
                                })
                }
                .sortedWith(
                    compareByDescending<JSONObject> { it.optBoolean("pinned") }
                        .thenByDescending { instant(it.str("latest_at")) }
                )
        if (selected != "all")
            TextButton({ selected = "all" }) {
                Text("${filters[selected]} · ${results.size}   ×", color = pine)
            }
        if (load.problem != null) load.Status { load.launch { fetch() } }
        when {
            page == null && load.problem == null -> Loading()
            page == null ->
                Empty(tr("消息暂未同步", "Messages unavailable"), icon = Icons.Outlined.Sync) {
                    Primary(tr("重新同步", "Retry")) { load.launch { fetch() } }
                }
            results.isEmpty() && cursor.isBlank() ->
                Empty(
                    when {
                        search && query.isBlank() -> tr("搜索会话", "Search chats")
                        search -> tr("未找到相关会话", "No matching conversations")
                        selected == "unread" -> tr("暂无未读消息", "No unread messages")
                        else -> tr("还没有消息", "No messages yet")
                    },
                    if (search) tr("按会话名、最近消息或草稿搜索", "Search names, recent messages or drafts")
                    else if (requests) ""
                    else tr("和徒友聊聊路线，或加入感兴趣的地点聊天室。", "Chat with hikers or join a destination chat."),
                ) {
                    if (!search && !requests) {
                        ChatPrimary(tr("发现地点聊天室", "Discover destination chats")) {
                            nav.open("discover")
                        }
                        TextButton({ nav.open("contacts") }) {
                            Text(tr("查看联系人", "View contacts"), color = iosBlue)
                        }
                    }
                }
            else ->
                LazyColumn {
                    items(results, key = { it.str("room_id").ifEmpty { it.str("kind") } }) { row ->
                        val id = row.str("room_id")
                        val draft = prefs.getString("$user/$id", "").orEmpty()
                        ThreadRow(
                            row,
                            draft,
                            {
                                when (row.str("kind")) {
                                    "plan" -> nav.open("notices")
                                    "center" -> nav.open("notifications")
                                    "outing" -> nav.open("outings")
                                    else -> nav.room(id)
                                }
                            },
                        ) { k ->
                            load.launch {
                                Api.patch(
                                    CHAT + "rooms/$id/me/",
                                    obj(
                                        k to !row.optBoolean(k),
                                        "expected_revision" to row.optInt("revision"),
                                    ),
                                )
                                fetch()
                            }
                        }
                    }
                    if (cursor.isNotBlank())
                        item {
                            TextButton({ load.launch { fetch(true) } }) {
                                Text(tr("加载更多会话", "Load more chats"))
                            }
                        }
                }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ThreadRow(row: JSONObject, draft: String, open: () -> Unit, update: (String) -> Unit) {
    val mutedInk = if (isSystemInDarkTheme()) Color(0xffababaf) else Color(0xff838386)
    var expanded by remember { mutableStateOf(false) }
    val type = row.str("type")
    val service = row.str("kind")
    val name = row.str("title")
    val unread = row.optInt("unread", row.optInt("pending"))
    val muted = row.optBoolean("muted")
    Row(
        Modifier.fillMaxWidth()
            .combinedClickable(onClick = open, onLongClick = { expanded = service.isEmpty() })
            .padding(start = 16.dp, end = 12.dp, top = 17.dp, bottom = 17.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (service.isNotBlank())
            Box(
                Modifier.size(50.dp)
                    .background(
                        when (service) {
                            "plan" -> Color(0xFF007AFF)
                            "center" -> Color(0xFF30B0C7)
                            else -> Color(0xFFFF9500)
                        },
                        CircleShape,
                    ),
                contentAlignment = Alignment.Center,
            ) {
                Icon(
                    when (service) {
                        "plan" -> Icons.Outlined.CalendarMonth
                        "center" -> Icons.Outlined.NotificationsActive
                        else -> Icons.Outlined.People
                    },
                    null,
                    tint = Color.White,
                )
            }
        else
            Portrait(
                name,
                row.str(if (type == "direct") "avatar_url" else "cover_url"),
                type,
                look = row.optJSONObject("avatar_look"),
            )
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    name,
                    Modifier.weight(1f),
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 17.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (row.optBoolean("pinned"))
                    Icon(Icons.Outlined.PushPin, null, Modifier.size(14.dp), tint = secondary)
                if (muted)
                    Icon(
                        Icons.Outlined.NotificationsOff,
                        null,
                        Modifier.size(14.dp),
                        tint = secondary,
                    )
                Text(stamp(row.str("latest_at")), fontSize = 12.sp, color = mutedInk)
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    if (draft.isNotBlank()) tr("[草稿] ", "[Draft] ") + draft else row.str("preview"),
                    Modifier.weight(1f),
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    fontSize = 15.sp,
                    color = mutedInk,
                )
                if (unread > 0)
                    Text(
                        if (unread > 99) "99+" else "$unread",
                        modifier =
                            Modifier.background(
                                    if (muted) Color.Gray else Color(0xffff3b30),
                                    CircleShape,
                                )
                                .padding(horizontal = 6.dp, vertical = 0.dp),
                        color = Color.White,
                        fontSize = 12.sp,
                        lineHeight = 20.sp,
                        fontWeight = FontWeight.Bold,
                    )
            }
        }
        Icon(
            Icons.Outlined.ChevronRight,
            null,
            Modifier.size(16.dp),
            tint = mutedInk.copy(alpha = .46f),
        )
        DropdownMenu(expanded, { expanded = false }) {
            val actions =
                mutableListOf(
                    "pinned" to if (row.optBoolean("pinned")) "取消置顶" else "置顶",
                    "muted" to if (muted) "取消免打扰" else "消息免打扰",
                )
            if (type == "destination")
                actions += "followed" to if (row.optBoolean("followed")) "取消关注" else "关注"
            actions += "hide" to "隐藏会话"
            actions.forEach { (key, label) ->
                DropdownMenuItem(
                    { Text(label) },
                    {
                        expanded = false
                        update(key)
                    },
                )
            }
        }
    }
    HorizontalDivider(
        Modifier.padding(start = 78.dp, end = 16.dp),
        color = mutedInk.copy(alpha = .13f),
    )
}

// Fetch only public catalog entries. Searches and viewport filtering stay on the device.
internal suspend fun publicPlaces(collect: suspend (List<JSONObject>) -> Unit) {
    val index = Api.get("hiking/spatial-catalog/?places_only=1").rows("destinations")
    index.chunked(20).forEach { chunk ->
        val ids = chunk.joinToString(",") { it.getString("id") }
        collect(Api.get("hiking/spatial-catalog/?destinations=$ids").rows())
    }
}

@Composable
internal fun Discover(nav: Navigation) {
    var query by remember { mutableStateOf("") }
    var places by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var viewport by remember { mutableStateOf<MapViewport?>(null) }
    var filter by remember { mutableStateOf<MapViewport?>(null) }
    val focus = remember { MapFocus(27.47 to 114.155, 10.5) }
    val loader = task()
    suspend fun refresh() {
        places = emptyList()
        publicPlaces { batch -> places += batch.filter { it.str("room_id").isNotBlank() } }
    }
    LaunchedEffect(Unit) { loader.run { refresh() } }
    val visible =
        places.filter { row ->
            val bounds = filter
            if (query.isNotBlank())
                row.str("name").contains(query.trim(), true) ||
                    row.options("aliases").any { it.contains(query.trim(), true) }
            else
                bounds == null ||
                    row.optDouble("center_lat") in bounds.south..bounds.north &&
                        row.optDouble("center_lon") in bounds.west..bounds.east
        }
    Column {
        Bar(tr("寻找地点聊天室", "Find destination chats"), nav::back)
        OutlinedTextField(
            query,
            {
                query = it
                filter = null
            },
            Modifier.fillMaxWidth().padding(12.dp),
            singleLine = true,
            placeholder = { Text(tr("输入地点名称", "Search destinations")) },
            leadingIcon = { Icon(Icons.Outlined.Search, null) },
        )
        Box(Modifier.fillMaxWidth().height(220.dp), contentAlignment = Alignment.BottomCenter) {
            TrailMap(
                modifier = Modifier.fillMaxSize(),
                focus = focus,
                onWindow = { viewport = it },
                pins =
                    visible.take(80).mapNotNull { d ->
                        val point = d.optDouble("center_lat") to d.optDouble("center_lon")
                        if (point.first.isFinite() && point.second.isFinite())
                            MapPin(d.str("room_id"), point, d.str("name"))
                        else null
                    },
                onPin = { roomId ->
                    visible.firstOrNull { it.str("room_id") == roomId }?.let {
                        nav.placeMap(it.str("id"), roomId)
                    }
                },
            )
            Button(
                {
                    query = ""
                    filter = viewport
                },
                Modifier.padding(10.dp),
                enabled = viewport != null,
                colors = ButtonDefaults.buttonColors(containerColor = pine),
            ) {
                Text(tr("搜索这片区域", "Search this area"))
            }
        }
        loader.Status { loader.launch { refresh() } }
        if (visible.isEmpty() && !loader.busy)
            Text(tr("没有找到地点聊天室", "No destination chats found"), Modifier.padding(20.dp))
        LazyColumn(contentPadding = PaddingValues(horizontal = 20.dp)) {
            items(visible) { d ->
                Link(
                    d.str("name"),
                    caption =
                        if (d.str("room_state") == "read_only") tr("只读", "Read only")
                        else d.str("region_code"),
                ) {
                    nav.placeMap(d.str("id"), d.str("room_id"))
                }
            }
        }
    }
}
