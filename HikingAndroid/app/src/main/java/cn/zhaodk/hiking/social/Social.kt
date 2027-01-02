package cn.zhaodk.hiking.social

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import cn.zhaodk.hiking.core.MapRecordingEntry
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.repeatOnLifecycle
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.tr
import cn.zhaodk.hiking.openNotifications
import coil.compose.AsyncImage
import java.time.*
import java.time.format.DateTimeFormatter
import java.time.temporal.ChronoUnit
import java.util.UUID
import kotlinx.coroutines.*
import org.json.JSONObject

internal const val CHAT = "hiking/map-chat/"

internal fun obj(vararg pairs: Pair<String, Any?>) =
    JSONObject().apply { pairs.forEach { (k, v) -> if (v != null) put(k, v) } }

internal fun uuid() = UUID.randomUUID().toString()

internal fun JSONObject.str(k: String) = if (isNull(k)) "" else optString(k)

internal fun JSONObject.rows(k: String = "items"): List<JSONObject> =
    optJSONArray(k)?.let { a -> (0 until a.length()).mapNotNull { a.optJSONObject(it) } }.orEmpty()

internal fun JSONObject.options(k: String): Set<String> =
    optJSONArray(k)?.let { a -> (0 until a.length()).map { a.optString(it) }.toSet() }.orEmpty()

internal fun instant(v: String) = runCatching { OffsetDateTime.parse(v).toInstant() }.getOrNull()

internal fun stamp(v: String, now: ZonedDateTime = ZonedDateTime.now()): String {
    val t = instant(v)?.atZone(now.zone) ?: return ""
    return when (ChronoUnit.DAYS.between(t.toLocalDate(), now.toLocalDate())) {
        0L -> t.format(DateTimeFormatter.ofPattern("HH:mm"))
        1L -> tr("昨天", "Yesterday")
        in 2L..6L -> t.format(DateTimeFormatter.ofPattern("EEE"))
        else -> t.format(DateTimeFormatter.ofPattern(if (t.year == now.year) "M/d" else "yyyy/M/d"))
    }
}

internal val pine: Color
    @Composable get() = if (isSystemInDarkTheme()) Color(0xFF87DBBA) else Color(0xFF0D614A)
internal val secondary: Color
    @Composable get() = MaterialTheme.colorScheme.onSurfaceVariant

internal data class Page(val kind: String, val id: String = "", val title: String = "")

internal class Navigation(
    start: Page,
    val login: () -> Unit,
    val record: (String, List<Pair<Double, Double>>) -> Unit,
    val close: () -> Unit,
    val mapRecord: (MapRecordingEntry) -> Unit,
    val placeMap: (String, String) -> Unit,
    val stack: androidx.compose.runtime.snapshots.SnapshotStateList<Page> = mutableStateListOf(start),
) {
    val current
        get() = stack.last()

    fun go(page: Page) {
        if (current == page) return
        // Chat and its map are the two sides of a single room. Don't build a
        // new navigation history for every toggle.
        if (stack.getOrNull(stack.lastIndex - 1) == page && current.id == page.id &&
            setOf(current.kind, page.kind) == setOf("room", "positions")
        ) back() else stack.add(page)
    }

    fun back() {
        if (stack.size > 1) stack.removeAt(stack.lastIndex) else close()
    }

    fun plan(id: String) = go(Page("plan", id))

    fun room(id: String) {
        if ((Api.userId == null || Api.guest)) login()
        else if (id.isNotBlank()) go(Page("room", id))
    }

    fun create(seed: String = "") {
        if ((Api.userId == null || Api.guest)) login() else go(Page("create", seed))
    }

    fun open(kind: String) {
        if (kind == "notifications") openNotifications()
        else if ((Api.userId == null || Api.guest) && kind !in setOf("discover", "find")) login()
        else go(Page(kind))
    }
}

@Composable
fun SocialScreen(
    teams: Boolean,
    roomId: String?,
    planId: String?,
    onLogin: () -> Unit,
    onRecord: () -> Unit,
    onChrome: (Boolean) -> Unit,
    onClose: () -> Unit,
    onTeamRecord: (String, List<Pair<Double, Double>>) -> Unit = { _, _ -> onRecord() },
    onMapRecord: ((MapRecordingEntry) -> Unit)? = null,
    onPlaceMap: ((String) -> Unit)? = null,
) {
    val login by rememberUpdatedState(onLogin)
    val mapRecord by rememberUpdatedState(onMapRecord)
    val placeMap by rememberUpdatedState(onPlaceMap)
    val record by rememberUpdatedState(onTeamRecord)
    val close by rememberUpdatedState(onClose)
    val chrome by rememberUpdatedState(onChrome)
    key(teams, roomId, planId, Api.userId) {
        val start = startPage(teams, roomId, planId)
        val history = rememberSaveable(saver = listSaver(
            save = { pages: androidx.compose.runtime.snapshots.SnapshotStateList<Page> ->
                pages.flatMap { listOf(it.kind, it.id, it.title) }
            },
            restore = { values -> values.chunked(3).map { Page(it[0], it[1], it[2]) }.toMutableStateList() },
        )) { mutableStateListOf(start) }
        val nav = remember {
            Navigation(start, { login() }, { id, line -> record(id, line) }, {
                history.clear()
                history.add(start)
                close()
            }, { entry ->
                mapRecord?.invoke(entry) ?: record(entry.planId.orEmpty(), entry.reference)
            }, { destination, room ->
                val open = placeMap
                if (open != null && validId(destination)) open(destination)
                else history.add(Page("place-map", room))
            }, history)
        }
        val pages = rememberSaveableStateHolder()
        val p = nav.current
        val tab = p.kind == "teams" || p.kind == "messages"
        BackHandler(!tab) { nav.back() }
        LaunchedEffect(tab) { chrome(tab) }
        DisposableEffect(Unit) { onDispose { chrome(true) } }
        Surface(
            modifier =
                Modifier.fillMaxSize()
                    .then(if (p.kind == "positions") Modifier else Modifier.statusBarsPadding().navigationBarsPadding())
                    .padding(bottom = if (tab) 84.dp else 0.dp),
            color = if (p.kind == "teampanel" && Api.userId != null && !Api.guest)
                Color.Transparent else MaterialTheme.colorScheme.background,
        ) {
            pages.SaveableStateProvider("${history.size}/${p.kind}/${p.id}") {
                if (
                    (Api.userId == null || Api.guest) &&
                        p.kind in
                            setOf(
                                "mine",
                                "outings",
                                "privacy",
                                "scheduled",
                                "saved",
                                "contacts",
                                "notices",
                                "place-map",
                                "positions",
                                "teampanel",
                            )
                )
                    SignedOut(nav)
                else
                    when (p.kind) {
                        "invalid" ->
                            Empty(tr("链接无效", "Invalid link"), icon = Icons.Outlined.LinkOff) {
                                Primary(tr("返回", "Back"), action = nav::back)
                            }
                        "signin" -> SignedOut(nav)
                        "creators" -> Creators(nav)
                        "author" -> PublicProfile(nav, p.id)
                        "person" -> Person(nav, p)
                        "messages",
                        "requests" -> Inbox(nav, p.kind == "requests")
                        "teams" -> TeamHome(nav)
                        "room" ->
                            if (Api.userId != null && !Api.guest) Conversation(nav, p.id)
                            else SignedOut(nav)
                        "plan" -> PlanDetail(nav, p.id)
                        "create",
                        "edit" ->
                            if (Api.userId != null && !Api.guest) PlanEditor(nav, p)
                            else SignedOut(nav)
                        "discover" -> Discover(nav)
                        "mine" -> MyPlans(nav)
                        "find" -> DiscoverPlans(nav)
                        "join" -> JoinTeam(nav, p.id)
                        "live" -> TeamLive(nav, p.id, p.title == "invite")
                        "positions" -> Positions(nav, p.id)
                        "teampanel" -> TeamEntrance(nav, teamCenter(p.id))
                        "place-map" -> PlacePresence(nav, p.id)
                        "plaza" -> Plaza(nav, p.id, p.title)
                        "cards" -> Cards(nav, p.id)
                        "notice-settings",
                        "topics",
                        "quiet",
                        "devices" -> NoticeSettings(nav, p.kind)
                        "room-policy" -> RoomPolicy(nav, p)
                        else -> Directory(nav, p)
                    }
            }
        }
    }
}

@Composable
internal fun Bar(
    title: String,
    back: (() -> Unit)? = null,
    leading: @Composable RowScope.() -> Unit = {},
    trailing: @Composable RowScope.() -> Unit = {},
) {
    Box(
        Modifier.fillMaxWidth().heightIn(min = 64.dp).padding(horizontal = 8.dp),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            title,
            modifier = Modifier.fillMaxWidth(.47f),
            fontSize = 17.sp,
            fontWeight = FontWeight.SemiBold,
            textAlign = TextAlign.Center,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
        Row(Modifier.align(Alignment.CenterStart), verticalAlignment = Alignment.CenterVertically) {
            if (back != null)
                IconButton(onClick = back, modifier = Modifier.padding(start = 6.dp)) {
                    Box(
                        Modifier.size(44.dp)
                            .border(.7.dp, secondary.copy(alpha = .28f), CircleShape),
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(Icons.Outlined.ChevronLeft, tr("返回", "Back"), Modifier.size(31.dp))
                    }
                }
            leading()
        }
        Row(
            Modifier.align(Alignment.CenterEnd),
            verticalAlignment = Alignment.CenterVertically,
            content = trailing,
        )
    }
}

@Composable
internal fun Primary(label: String, enabled: Boolean = true, action: () -> Unit) {
    Button(
        onClick = action,
        enabled = enabled,
        colors =
            ButtonDefaults.buttonColors(
                containerColor = pine,
                contentColor = if (isSystemInDarkTheme()) Color.Black else Color.White,
            ),
        modifier = Modifier.heightIn(min = 46.dp),
    ) {
        Text(label, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
internal fun Link(
    label: String,
    icon: ImageVector? = null,
    caption: String = "",
    onClick: () -> Unit,
) {
    HorizontalDivider(color = secondary.copy(alpha = .15f))
    Row(
        Modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = 16.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        if (icon != null) Icon(icon, null, tint = pine)
        Column(Modifier.weight(1f)) {
            Text(label, fontSize = 17.sp)
            if (caption.isNotBlank()) Text(caption, color = secondary, fontSize = 14.sp)
        }
        Icon(Icons.Outlined.ChevronRight, null, tint = secondary.copy(alpha = .55f))
    }
}

@Composable
internal fun Empty(
    title: String,
    description: String = "",
    icon: ImageVector = Icons.Outlined.Forum,
    actions: @Composable ColumnScope.() -> Unit = {},
) {
    Column(
        Modifier.fillMaxSize().padding(28.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        if (icon == Icons.Outlined.Forum) {
            MessageIcon()
        } else Icon(icon, null, Modifier.size(58.dp), tint = secondary.copy(alpha = .7f))
        Text(
            title,
            fontSize = 21.sp,
            fontWeight = FontWeight.SemiBold,
            textAlign = TextAlign.Center,
        )
        if (description.isNotBlank())
            Text(description, color = secondary, textAlign = TextAlign.Center, fontSize = 15.sp)
        actions()
    }
}

@Composable
private fun MessageIcon() {
    val tint = if (isSystemInDarkTheme()) Color(0xff98989d) else Color(0xff8e8e93)
    Canvas(Modifier.size(70.dp, 57.dp)) {
        val path =
            Path().apply {
                moveTo(54f, 14f)
                quadraticTo(54f, 4f, 44f, 4f)
                lineTo(12f, 4f)
                quadraticTo(3f, 4f, 3f, 14f)
                lineTo(3f, 33f)
                quadraticTo(3f, 43f, 14f, 43f)
                lineTo(14f, 53f)
                lineTo(26f, 43f)
                lineTo(31f, 43f)
                moveTo(40f, 17f)
                lineTo(64f, 17f)
                quadraticTo(73f, 17f, 73f, 26f)
                lineTo(73f, 40f)
                quadraticTo(73f, 50f, 64f, 50f)
                lineTo(64f, 59f)
                lineTo(52f, 50f)
                lineTo(40f, 50f)
                quadraticTo(31f, 50f, 31f, 40f)
                lineTo(31f, 26f)
                quadraticTo(31f, 17f, 40f, 17f)
                close()
            }
        path.transform(
            androidx.compose.ui.graphics.Matrix().apply {
                scale(size.width / 76f, size.height / 62f)
            }
        )
        drawPath(
            path,
            tint,
            style = Stroke(3.8.dp.toPx(), join = androidx.compose.ui.graphics.StrokeJoin.Round),
        )
    }
}

@Composable
internal fun SignedOut(nav: Navigation) {
    Column(
        Modifier.fillMaxSize().padding(top = 38.dp, start = 20.dp, end = 20.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        MessageIcon()
        Spacer(Modifier.height(16.dp))
        Text(
            tr("登录后查看消息", "Sign in to view messages"),
            fontSize = 21.sp,
            fontWeight = FontWeight.Bold,
            textAlign = TextAlign.Center,
        )
        Text(
            tr("查看行程通知、同行申请和聊天消息。", "See trip alerts, requests and chats."),
            fontSize = 15.sp,
            color = if (isSystemInDarkTheme()) Color(0xff98989d) else Color(0xff8e8e93),
            textAlign = TextAlign.Center,
        )
        Spacer(Modifier.height(8.dp))
        Box(
            Modifier.heightIn(min = 48.dp).clickable { nav.login() },
            contentAlignment = Alignment.Center,
        ) {
            Text(
                tr("登录", "Sign in"),
                Modifier.background(pine, CircleShape).padding(horizontal = 10.dp, vertical = 4.dp),
                color = if (isSystemInDarkTheme()) Color.Black else Color.White,
                fontSize = 15.sp,
                lineHeight = 20.sp,
            )
        }
        TextButton({ nav.open("discover") }) {
            Text(tr("寻找地点聊天室", "Find destination chats"), color = pine, fontSize = 15.sp)
        }
    }
}

@Composable
internal fun ChatPrimary(text: String, action: () -> Unit) {
    Button(
        action,
        Modifier.heightIn(min = 48.dp),
        colors = ButtonDefaults.buttonColors(containerColor = iosBlue, contentColor = Color.White),
        contentPadding = PaddingValues(horizontal = 28.dp, vertical = 12.dp),
    ) {
        Text(text, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
    }
}

internal fun portraitColor(name: String) = name.codePoints().reduce(0) { a, b -> (a * 31 + b) % 5 }

@Composable
internal fun Portrait(
    name: String,
    url: String = "",
    type: String = "direct",
    size: Int = 50,
    look: JSONObject? = null,
) {
    val shade =
        listOf(
            Color(0xff086945),
            Color(0xff245794),
            Color(0xff804d21),
            Color(0xff694591),
            Color(0xff1c6978),
        )[portraitColor(name)]
    val fill =
        if (type == "direct")
            Brush.verticalGradient(
                listOf(androidx.compose.ui.graphics.lerp(shade, Color.White, .2f), shade)
            )
        else Brush.verticalGradient(listOf(Color(0xFFE2EEE4), Color(0xFFE2EEE4)))
    Box(
        Modifier.size(size.dp)
            .clip(CircleShape)
            .background(
                if (type == "direct" && look != null && url.isBlank())
                    Brush.verticalGradient(listOf(Color(0xfff1d7b7), Color(0xffceaa79)))
                else fill
            ),
        contentAlignment = Alignment.Center,
    ) {
        if (type == "direct") {
            if (look != null && url.isBlank())
                cn.zhaodk.hiking.TrailAvatar(
                    look,
                    Modifier.fillMaxSize().graphicsLayer {
                        scaleX = 2.4f
                        scaleY = 2.4f
                        transformOrigin = androidx.compose.ui.graphics.TransformOrigin(.5f, .03f)
                    },
                )
            else
                Text(
                    if (name.isEmpty()) "徒"
                    else name.substring(name.offsetByCodePoints(name.length, -1)),
                    color = Color.White,
                    fontSize = (size * .46f).sp,
                    fontWeight = FontWeight.SemiBold,
                )
        } else
            Icon(
                if (type == "team") Icons.Outlined.Groups else Icons.Outlined.Landscape,
                null,
                Modifier.size((size * .78f).dp),
                tint = Color(0xFF246649),
            )
        if (url.startsWith("https://"))
            AsyncImage(url, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
    }
}

@Composable
internal fun Loading() {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        CircularProgressIndicator(color = pine)
    }
}

internal class TaskState(private val scope: CoroutineScope, private val owner: String?) {
    var problem by mutableStateOf<String?>(null)
    var busy by mutableStateOf(false)
    var retryable by mutableStateOf(false)
        private set

    fun launch(block: suspend () -> Unit) {
        if (busy) return
        busy = true
        scope.launch { this@TaskState.run(block) }
    }

    suspend fun run(block: suspend () -> Unit) {
        busy = true
        problem = null
        retryable = false
        try {
            if (owner == null) block()
            else withContext(cn.zhaodk.hiking.core.AccountScope(owner)) { block() }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            retryable = retryDelivery(e)
            problem = e.message?.take(140) ?: tr("请求失败，请稍后重试", "Request failed. Try again later.")
        } finally {
            busy = false
        }
    }
}

// Retry transport errors only while the same screen and account stay in the foreground.
@Composable
internal fun TaskState.resync(enabled: Boolean, refresh: suspend () -> Unit) {
    val current by rememberUpdatedState(refresh)
    val lifecycle = androidx.lifecycle.compose.LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(lifecycle, enabled, this) {
        if (!enabled) return@LaunchedEffect
        lifecycle.repeatOnLifecycle(androidx.lifecycle.Lifecycle.State.STARTED) {
            var pause = 3500L
            snapshotFlow { retryable && problem != null && !busy }
                .collect { ready ->
                    if (!ready) {
                        pause = 3500L
                        return@collect
                    }
                    while (isActive && retryable && problem != null && !busy) {
                        delay(pause)
                        if (busy || !retryable || problem == null) break
                        this@resync.run { current() }
                        pause = (pause * 2).coerceAtMost(56000L)
                    }
                }
        }
    }
}

@Composable
internal fun task(): TaskState {
    val scope = rememberCoroutineScope()
    val owner = Api.userId
    return remember(scope, owner) { TaskState(scope, owner) }
}

@Composable
internal fun TaskState.Status(retry: (() -> Unit)? = null) {
    if (busy) LinearProgressIndicator(Modifier.fillMaxWidth(), color = pine)
    problem?.let { msg ->
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                msg,
                Modifier.weight(1f),
                color = MaterialTheme.colorScheme.error,
                fontSize = 14.sp,
            )
            TextButton({ if (retry != null) retry() else problem = null }) {
                Text(if (retry != null) tr("重试", "Retry") else tr("关闭", "Dismiss"))
            }
        }
    }
}

@Composable
internal fun Confirm(title: String, text: String, cancel: () -> Unit, action: () -> Unit) {
    AlertDialog(
        onDismissRequest = cancel,
        title = { Text(title) },
        text = { Text(text) },
        confirmButton = { TextButton(action) { Text(tr("确认", "Confirm")) } },
        dismissButton = { TextButton(cancel) { Text(tr("取消", "Cancel")) } },
    )
}

internal fun validId(value: String): Boolean =
    value.length == 36 &&
        runCatching { UUID.fromString(value).toString().equals(value, true) }.getOrDefault(false)

internal fun startPage(teams: Boolean, room: String?, destination: String?): Page {
    val invalid = Page("invalid")
    if (room?.startsWith("mapprofile:") == true) {
        val source = room.substringAfter(':').substringBefore(':')
        val person = room.substringAfter(':').substringAfter(':', "")
        return if (validId(source) && validId(person)) Page("person", person, source) else invalid
    }
    if (room == "teampanel") return Page("teampanel")
    if (room?.startsWith("teampanel:") == true) {
        val point = room.substringAfter(':')
        return if (point.length <= 48 && teamCenter(point) != null) Page("teampanel", point) else invalid
    }
    if (room?.startsWith("teammap:") == true) {
        val id = room.substringAfter(':')
        return if (validId(id)) Page("positions", id) else invalid
    }
    if (!room.isNullOrBlank()) return if (validId(room)) Page("room", room) else invalid
    if (destination.isNullOrBlank()) return Page(if (teams) "teams" else "messages")
    if (destination.length > 200) return invalid
    if (
        destination in
            setOf(
                "mine",
                "find",
                "join",
                "outings",
                "privacy",
                "scheduled",
                "saved",
                "contacts",
                "discover",
                "notices",
                "notice-settings",
                "creators",
                "signin",
            )
    )
        return Page(destination)
    if (validId(destination)) return Page("plan", destination)
    val id = destination.substringAfter(':', "")
    return when (destination.substringBefore(':')) {
        "author" -> if (validId(id) || id == "demo") Page("author", id) else invalid
        "place-map" -> if (validId(id)) Page("place-map", id) else invalid
        "teamcode" -> if (id.matches(Regex("[0-9]{6}"))) Page("join", id) else invalid
        "invite" ->
            if (
                validId(id.substringBefore('.')) &&
                    id.substringAfter('.', "").matches(Regex("[0-9a-f]{64}"))
            )
                Page("join", id)
            else invalid
        "plaza" -> {
            val args = id.split(':')
            if (
                args.size > 4 ||
                    args.getOrNull(0).orEmpty().let { it.isNotBlank() && !validId(it) } ||
                    args.getOrNull(1).orEmpty().let { it.isNotBlank() && !validId(it) } ||
                    args.getOrNull(2).orEmpty().let {
                        it.isNotBlank() && runCatching { LocalDate.parse(it) }.isFailure
                    } ||
                    args.getOrNull(3).orEmpty().let { it.isNotBlank() && !validId(it) }
            )
                invalid
            else Page("plaza", args.first(), args.drop(1).joinToString(":"))
        }
        "new" -> {
            val seed = id.split(':')
            if (
                seed.size > 3 ||
                    seed.take(2).any { it != "" && !validId(it) } ||
                    seed.size == 3 && runCatching { LocalDate.parse(seed.last()) }.isFailure
            )
                invalid
            else Page("create", destination)
        }
        else -> invalid
    }
}
