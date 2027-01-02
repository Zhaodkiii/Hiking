package cn.zhaodk.hiking

import android.app.Application
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.*
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import androidx.compose.animation.core.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import androidx.lifecycle.ViewModel
import androidx.lifecycle.compose.LifecycleResumeEffect
import cn.zhaodk.hiking.core.*
import cn.zhaodk.hiking.explore.*
import cn.zhaodk.hiking.recording.*
import cn.zhaodk.hiking.social.*
import coil.ImageLoader
import coil.ImageLoaderFactory
import coil.decode.SvgDecoder
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch

class HikingApp : Application(), ImageLoaderFactory {
    override fun onCreate() {
        super.onCreate()
        Api.init(this)
        cn.zhaodk.hiking.push.MobilePush.start(this)
    }

    override fun newImageLoader() =
        ImageLoader.Builder(this).components { add(SvgDecoder.Factory()) }.build()
}

private val incoming = MutableStateFlow<String?>(null)

fun openNotifications() {
    incoming.value = "notifications"
}

internal class RecordingLaunch : ViewModel() {
    var entry by mutableStateOf<MapRecordingEntry?>(null)
}

class MainActivity : ComponentActivity() {
    private val recordingLaunch by viewModels<RecordingLaunch>()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (savedInstanceState == null) handle(intent)
        setContent {
            val dark = isSystemInDarkTheme()
            val scheme =
                if (dark)
                    darkColorScheme(
                        primary = Color(0xFF86DABC),
                        background = Color(0xFF101211),
                        surface = Color(0xFF171918),
                    )
                else
                    lightColorScheme(
                        primary = Color(0xff08654f),
                        background = Color.White,
                        surface = Color.White,
                        onBackground = Color(0xFF121413),
                    )
            MaterialTheme(colorScheme = scheme) {
                Surface(Modifier.fillMaxSize()) { NavigationRoot(recordingLaunch) }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        cn.zhaodk.hiking.push.MobilePush.refresh()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handle(intent)
    }

    private fun handle(intent: Intent) {
        if (intent.action == "cn.zhaodk.hiking.NOTICES") openNotifications()
        val uri = intent.data
        if (
            intent.action == "cn.zhaodk.hiking.RECORD" ||
                uri?.scheme == "hiking" && uri.host == "recording"
        )
            incoming.value = "record"
        if (
            uri?.scheme == "hiking" &&
                uri.host == "invite" &&
                uri.pathSegments.size == 1 &&
                Regex("[a-f0-9-]{36}[.][a-f0-9]{64}").matches(uri.lastPathSegment.orEmpty())
        )
            incoming.value = "plan:invite:${uri.lastPathSegment}"
        if (
            uri?.scheme == "hiking" &&
                uri.host == "team" &&
                uri.pathSegments.size == 1 &&
                Regex("[0-9]{6}").matches(uri.lastPathSegment.orEmpty())
        )
            incoming.value = "plan:teamcode:${uri.lastPathSegment}"
        if (uri?.scheme == "hiking" && uri.host == "plan" && uri.pathSegments.size == 1)
            runCatching { java.util.UUID.fromString(uri.lastPathSegment) }
                .getOrNull()
                ?.let { incoming.value = "plan:$it" }
    }
}

@Composable
private fun NavigationRoot(launch: RecordingLaunch) {
    var tab by rememberSaveable { mutableStateOf("home") }
    val stack =
        rememberSaveable(
            saver =
                androidx.compose.runtime.saveable.listSaver<
                    androidx.compose.runtime.snapshots.SnapshotStateList<String>,
                    String,
                >(
                    save = { it.toList() },
                    restore = { it.toMutableStateList() },
                )
        ) {
            mutableStateListOf<String>()
        }
    var editing by remember { mutableStateOf(false) }
    var chrome by remember { mutableStateOf(true) }
    val session by Api.session.collectAsState()
    val owner = session?.optString("user_id")
    var team by remember(owner) { mutableStateOf(false) }
    val screen = stack.lastOrNull() ?: tab
    fun pop() {
        if (stack.lastOrNull() == "record") launch.entry = null
        if (stack.isNotEmpty()) stack.removeAt(stack.lastIndex) else tab = "home"
    }
    fun push(destination: String) {
        val v = if (destination == "plan:signin") "login" else destination
        if (v == tab) {
            stack.clear()
            launch.entry = null
        } else if (v in stack) {
            while (stack.last() != v) pop()
        } else stack.add(v)
    }
    fun openRecording(request: MapRecordingEntry) {
        if (request.owner != Api.userId.orEmpty()) return
        if ("record" !in stack) launch.entry = request
        push("record")
    }
    fun fromMap(request: MapRecordingEntry) {
        val state = Recorder.state.value
        request.forAccount(Api.userId, state.owner == request.owner && state.hike != null)
            ?.let(::openRecording)
    }
    fun record(path: List<Pair<Double, Double>>) {
        openRecording(MapRecordingEntry(Api.userId.orEmpty(), reference = path))
    }
    fun login() {
        push("login")
    }
    LaunchedEffect(owner, tab, stack.size) {
        if (owner != null && !Api.guest) runCatching { hasCreatedTeams() }.onSuccess { team = it }
        else team = false
        if (!team && tab == "teams") tab = "home"
    }
    val context = androidx.compose.ui.platform.LocalContext.current.applicationContext
    LaunchedEffect(owner) {
        if (launch.entry?.owner != owner.orEmpty()) launch.entry = null
        Recorder.prepare(context, owner.orEmpty())
    }
    LaunchedEffect(Unit) {
        kotlinx.coroutines.delay(550)
        warmPortrait(context)
    }
    val scope = rememberCoroutineScope()
    val badge by badgeState.collectAsState()
    val unread = if (badge.first == owner && owner != null && !Api.guest) badge.second else 0
    LifecycleResumeEffect(owner, screen) {
        val job =
            scope.launch {
                if (owner != null && !Api.guest && stack.isEmpty() && screen != "messages") {
                    runCatching { Api.get(CHAT + "inbox/?limit=1&folder=main") }
                        .onSuccess {
                            if (it.has("badge")) updateChatBadge(owner, it.optInt("badge"))
                        }
                } else if (owner == null) updateChatBadge(null, 0)
            }
        onPauseOrDispose { job.cancel() }
    }
    val request by incoming.collectAsState()
    LaunchedEffect(request) {
        request?.let {
            if (it == "record") record(emptyList()) else push(it)
            incoming.value = null
        }
    }
    BackHandler(stack.isNotEmpty() || tab != "home") { pop() }
    val hold = androidx.compose.runtime.saveable.rememberSaveableStateHolder()
    Box(Modifier.fillMaxSize()) {
        val active = screen
        val entry = launch.entry?.takeIf { it.owner == owner.orEmpty() }
        val visiblePages = retainedPages(tab, stack)
        for ((index, screen) in visiblePages.withIndex()) {
            val pageOwner = if (screen == "login" || screen == "settings") "account" else owner
            key(screen, pageOwner) {
                MapPage(
                    covered = screen != active,
                    underSheet = active.startsWith("room:teampanel") && index == visiblePages.lastIndex - 1,
                    recording = screen == "record",
                ) {
                    hold.SaveableStateProvider("$pageOwner/$screen") {
                        when {
                            screen == "home" || screen.startsWith("live:") ->
                                ExploreScreen(
                                    ::record,
                                    { tab = "me" },
                                    { push("room:$it") },
                                    { push("plan:$it") },
                                    { chrome = it },
                                    onMapRecord = ::fromMap,
                                    initialDestinationId = screen.removePrefix("live:").takeIf { screen.startsWith("live:") },
                                    onExitLive = if (screen.startsWith("live:")) ::pop else null,
                                )
                            screen == "me" -> ProfilePage(::push) { editing = it }
                            screen == "login" -> LoginPage(::pop)
                            screen == "record" ->
                                RecordingScreen(
                                    entry?.reference.orEmpty(),
                                    ::pop,
                                    { push("plan:mine") },
                                    { push("messages") },
                                    planId = entry?.planId,
                                    mapEntry = entry?.takeIf { it.roomId.isNotEmpty() },
                                    onRoom = { push("room:$it") },
                                )
                            screen.startsWith("activity:") ->
                                ProfileHikePage(screen.substringAfter(':'), ::pop, ::record)
                            screen == "record-new" ->
                                LaunchedEffect(Unit) {
                                    pop()
                                    record(emptyList())
                                }
                            screen == "history-import" ->
                                HistoryScreen(
                                    ::pop,
                                    ::record,
                                    { push("cloud") },
                                    { push("plan:mine") },
                                    importOnOpen = true,
                                )
                            screen == "history" ->
                                HistoryScreen(::pop, ::record, { push("cloud") }, { push("plan:mine") })
                            screen == "favorites" || screen == "offline" ->
                                SavedRoutes(
                                    onRecord = ::record,
                                    onBack = ::pop,
                                    favorites = screen == "favorites",
                                    onRoom = { push("room:$it") },
                                    onPlan = { push("plan:$it") },
                                    onProfile = { push("login") },
                                )
                            screen == "wardrobe" -> Wardrobe(::pop)
                            screen == "settings" || screen.startsWith("settings/") ->
                                SettingsPage(screen, ::pop, ::push)
                            screen == "destinations" -> DestinationManagement(::pop)
                            screen == "identities" -> IdentityPage(::pop)
                            screen == "cloud" -> CloudHistory(::pop)
                            screen == "notifications" -> Notices(::pop, ::login)
                            else ->
                                SocialScreen(
                                    screen == "teams",
                                    screen.takeIf { it.startsWith("room:") }?.substringAfter(':'),
                                    screen.takeIf { it.startsWith("plan:") }?.substringAfter(':'),
                                    ::login,
                                    { record(emptyList()) },
                                    { chrome = it },
                                    ::pop,
                                    { id, line ->
                                        openRecording(MapRecordingEntry(Api.userId.orEmpty(),
                                            planId = id.takeIf { it.isNotBlank() }, reference = line))
                                    },
                                    onMapRecord = ::fromMap,
                                    onPlaceMap = { push("live:$it") },
                                )
                        }
                    }
                }
            }
        }
        if (stack.isEmpty() && !editing && (chrome || tab == "me")) {
            val items = buildList {
                add(BarItem("home", tr("首页", "Home"), Icons.Default.Home))
                add(BarItem("record", tr("徒步记录", "Record"), Icons.Default.Hiking))
                if (team) add(BarItem("teams", tr("队伍", "Teams"), Icons.Default.People))
                add(BarItem("messages", tr("消息", "Messages"), Icons.Default.Forum))
                add(BarItem("me", tr("我的", "Me"), Icons.Default.Person))
            }
            Surface(
                modifier =
                    Modifier.align(Alignment.BottomCenter)
                        .navigationBarsPadding()
                        .padding(horizontal = 19.dp, vertical = 8.dp)
                        .widthIn(max = 490.dp)
                        .fillMaxWidth(),
                shape = CircleShape,
                border = BorderStroke(.65.dp, MaterialTheme.colorScheme.onSurface.copy(.085f)),
                shadowElevation = 3.dp,
                color = MaterialTheme.colorScheme.surface.copy(alpha = .97f),
            ) {
                BoxWithConstraints(Modifier.padding(5.dp)) {
                    val span = maxWidth / items.size
                    val activeIndex = items.indexOfFirst { it.id == tab }.coerceAtLeast(0)
                    val left by
                        animateDpAsState(
                            span * activeIndex,
                            spring(.82f, 450f),
                            label = "tab selection",
                        )
                    Box(
                        Modifier.offset { IntOffset(left.roundToPx(), 0) }
                            .width(span)
                            .height(52.dp)
                            .background(
                                MaterialTheme.colorScheme.onSurface.copy(.065f),
                                CircleShape,
                            )
                    )
                    Row(Modifier.selectableGroup()) {
                        items.forEach { item ->
                            val active = tab == item.id
                            val size by
                                animateFloatAsState(
                                    if (active) 1.06f else 1f,
                                    spring(.52f, 510f),
                                    label = "tab icon",
                                )
                            val color =
                                if (active) MaterialTheme.colorScheme.primary
                                else MaterialTheme.colorScheme.onSurface
                            Column(
                                Modifier.weight(1f)
                                    .clip(CircleShape)
                                    .selectable(active, role = Role.Tab) {
                                        if (item.id == "record") record(emptyList())
                                        else {
                                            chrome = true
                                            tab = item.id
                                        }
                                    }
                                    .padding(vertical = 6.dp),
                                horizontalAlignment = Alignment.CenterHorizontally,
                            ) {
                                Box {
                                    Icon(
                                        item.icon,
                                        null,
                                        Modifier.size(26.dp).graphicsLayer {
                                            scaleX = size
                                            scaleY = size
                                        },
                                        tint = color,
                                    )
                                    if (item.id == "messages" && unread > 0)
                                        Box(
                                            Modifier.align(Alignment.TopEnd)
                                                .offset(x = 13.dp, y = (-5).dp)
                                                .height(18.dp)
                                                .widthIn(min = 18.dp)
                                                .background(Color(0xffff3b30), CircleShape)
                                                .padding(horizontal = 4.dp),
                                            contentAlignment = Alignment.Center,
                                        ) {
                                            Text(
                                                if (unread > 99) "99+" else unread.toString(),
                                                fontSize = 12.sp,
                                                lineHeight = 14.sp,
                                                color = Color.White,
                                                fontWeight = FontWeight.Bold,
                                            )
                                        }
                                }
                                Text(
                                    item.title,
                                    color = color,
                                    fontSize = 11.sp,
                                    lineHeight = 14.sp,
                                    fontWeight = FontWeight.Medium,
                                    maxLines = 1,
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

private val badgeState = MutableStateFlow<Pair<String?, Int>>(null to 0)

internal fun updateChatBadge(userId: String?, count: Int) {
    if (Api.userId == userId) badgeState.value = userId to count.coerceAtLeast(0)
}

private data class BarItem(val id: String, val title: String, val icon: ImageVector)
