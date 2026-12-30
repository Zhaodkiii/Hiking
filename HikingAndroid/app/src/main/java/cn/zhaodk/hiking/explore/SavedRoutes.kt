package cn.zhaodk.hiking.explore

import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.tr
import kotlinx.coroutines.*
import org.json.JSONObject

@Composable
fun SavedRoutes(
    onRecord: (List<LatLon>) -> Unit,
    onBack: () -> Unit,
    favorites: Boolean = false,
    onRoom: ((String) -> Unit)? = null,
    onPlan: ((String) -> Unit)? = null,
    onProfile: (() -> Unit)? = null,
) {
    val context = LocalContext.current
    val owner = Api.userId?.takeUnless { Api.guest }
    val actions = TrailActions(onRecord, onRoom, onPlan, onProfile)
    val store = remember(owner) { RouteStore(context) }
    val scope = rememberCoroutineScope()
    var tab by rememberSaveable { mutableIntStateOf(if (favorites) 1 else 0) }
    var order by rememberSaveable { mutableIntStateOf(0) }
    var open by remember { mutableStateOf<Route?>(null) }
    var place by remember { mutableStateOf<Place?>(null) }
    var delete by remember { mutableStateOf<Route?>(null) }
    var downloads by remember { mutableStateOf<List<Route>>(emptyList()) }
    var paused by remember { mutableStateOf<List<Route>>(emptyList()) }
    var sizes by remember { mutableStateOf<Map<String, Long>>(emptyMap()) }
    var bookmarks by remember { mutableStateOf<List<Place>>(emptyList()) }
    var favoriteRows by remember(owner) { mutableStateOf<List<JSONObject>>(emptyList()) }
    var cursor by remember(owner) { mutableStateOf("") }
    var retry by remember { mutableIntStateOf(0) }
    var loading by remember { mutableStateOf(false) }
    var failed by remember { mutableStateOf(false) }

    suspend fun loadFavorites(more: Boolean) {
        loading = true
        failed = false
        try {
            val after = if (more && cursor.isNotEmpty()) "?cursor=${Uri.encode(cursor)}" else ""
            val result = Api.get("hiking/me/favorites/$after")
            favoriteRows =
                ((if (more) favoriteRows else emptyList()) + result.rows()).distinctBy {
                    it.text("route_id")
                }
            cursor = result.text("next_cursor")
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        } finally {
            loading = false
        }
    }
    val workers by
        remember(context) {
                androidx.work.WorkManager.getInstance(context).getWorkInfosByTagFlow(DOWNLOAD_TAG)
            }
            .collectAsState(emptyList())
    val prefix = downloadName("")
    val active =
        workers
            .filterNot { it.state.isFinished }
            .mapNotNull { info ->
                info.tags
                    .firstOrNull { it.startsWith(prefix) }
                    ?.removePrefix(prefix)
                    ?.let { it to info }
            }
            .toMap()
    LaunchedEffect(owner, tab) {
        if (tab == 0) {
            store.reconcile()
            retry++
        }
    }
    LaunchedEffect(owner, tab, retry, open, place, workers.map { it.state }) {
        if (open != null || place != null) return@LaunchedEffect
        when (tab) {
            0 -> {
                downloads = store.downloaded()
                paused = store.downloaded(paused = true)
                sizes =
                    withContext(Dispatchers.IO) {
                        (downloads + paused).associate { it.version to store.bytes(it) }
                    }
            }
            1 -> if (owner != null) loadFavorites(false)
            2 -> bookmarks = store.savedPlaces()
        }
    }
    val labels = listOf(tr("已下载", "Downloads"), tr("收藏线路", "Routes"), tr("收藏地点", "Places"))
    BackHandler(onBack = onBack)
    Surface(
        Modifier.fillMaxSize(),
        color =
            if (tab == 0) MaterialTheme.colorScheme.background
            else if (isSystemInDarkTheme()) Color(0xff111214) else Color(0xfff2f2f7),
    ) {
        Column(Modifier.navigationBarsPadding()) {
            Box(Modifier.padding(horizontal = 16.dp)) {
                cn.zhaodk.hiking.PageBar(
                    if (tab == 0) tr("离线下载", "Offline downloads") else labels[tab],
                    onBack,
                )
            }
            BoxWithConstraints(
                Modifier.padding(horizontal = 16.dp)
                    .padding(top = 16.dp)
                    .fillMaxWidth()
                    .background(Color.Gray.copy(.14f), CircleShape)
                    .padding(3.dp)
            ) {
                val third = maxWidth / labels.size
                val x by
                    animateDpAsState(third * tab, spring(.86f, 530f), label = "library segment")
                Box(
                    Modifier.offset { IntOffset(x.roundToPx(), 0) }
                        .width(third)
                        .height(26.dp)
                        .background(MaterialTheme.colorScheme.surface, CircleShape)
                )
                Row(Modifier.fillMaxWidth().selectableGroup()) {
                    labels.forEachIndexed { i, label ->
                        Box(
                            Modifier.weight(1f).heightIn(min = 26.dp).clip(CircleShape).selectable(
                                i == tab,
                                role = Role.Tab,
                            ) {
                                tab = i
                            },
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                label,
                                fontSize = 13.sp,
                                fontWeight =
                                    if (i == tab) FontWeight.SemiBold else FontWeight.Medium,
                            )
                        }
                    }
                }
            }
            key(tab) {
                LazyColumn(
                    Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    when (tab) {
                        0 -> {
                            if (active.isNotEmpty())
                                item { SectionTitle(tr("下载任务", "Downloads in progress")) }
                            items(active.keys.toList(), key = { "worker-$it" }) { version ->
                                val info = active.getValue(version)
                                val percent = info.progress.getInt("progress", 0)
                                val label =
                                    paused.firstOrNull { it.version == version }?.title
                                        ?: tr("离线线路", "Offline route")
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Column(Modifier.weight(1f)) {
                                        Text(label, fontWeight = FontWeight.SemiBold)
                                        if (info.state == androidx.work.WorkInfo.State.RUNNING) {
                                            Text(
                                                tr("下载中 $percent%", "Downloading $percent%"),
                                                color = muted(),
                                            )
                                            LinearProgressIndicator(
                                                progress = { percent / 100f },
                                                modifier = Modifier.fillMaxWidth(),
                                            )
                                        } else
                                            Text(
                                                tr("等待网络或重试", "Waiting for network or retry"),
                                                color = muted(),
                                            )
                                    }
                                    TextButton({
                                        androidx.work.WorkManager.getInstance(context)
                                            .cancelWorkById(info.id)
                                    }) {
                                        Text(
                                            if (paused.any { it.version == version })
                                                tr("暂停", "Pause")
                                            else tr("取消", "Cancel")
                                        )
                                    }
                                }
                            }
                            val stopped = paused.filterNot { it.version in active }
                            if (stopped.isNotEmpty())
                                item { SectionTitle(tr("暂停的下载", "Paused downloads")) }
                            items(stopped, key = { "partial-" + it.version }) { row ->
                                RouteRow(row, { open = row }) {
                                    IconButton({ delete = row }) {
                                        Icon(
                                            Icons.Outlined.DeleteOutline,
                                            tr("移除未完成文件", "Discard partial files"),
                                        )
                                    }
                                }
                                TextButton({ open = row }) {
                                    Text(
                                        tr("继续下载", "Resume download") +
                                            "  ·  " +
                                            android.text.format.Formatter.formatFileSize(
                                                context,
                                                sizes[row.version] ?: 0,
                                            )
                                    )
                                }
                            }
                            if (downloads.isEmpty() && paused.isEmpty() && active.isEmpty())
                                item {
                                    EmptyLibrary(
                                        tr("还没有下载线路", "No downloaded routes"),
                                        tr(
                                            "在线路详情下载指定版本，断网后可从这里打开。",
                                            "Download a route on its detail screen to use it offline.",
                                        ),
                                        offline = true,
                                    )
                                }
                            else
                                item {
                                    ChoiceMenu(
                                        listOf(
                                            tr("最近下载", "Most recent"),
                                            tr("占用空间", "File size"),
                                            tr("版本号", "Version"),
                                        ),
                                        order,
                                    ) {
                                        order = it
                                    }
                                }
                            val listed =
                                when (order) {
                                    1 -> downloads.sortedByDescending { sizes[it.version] ?: 0L }
                                    2 -> downloads.sortedByDescending { it.number }
                                    else -> downloads
                                }
                            items(listed, key = { it.version }) { row ->
                                RouteRow(row, { open = row }) {
                                    IconButton({ delete = row }) {
                                        Icon(
                                            Icons.Outlined.DeleteOutline,
                                            tr("删除本机副本", "Delete local copy"),
                                        )
                                    }
                                }
                                if (store.revoked(row.version))
                                    Text(
                                        tr("此版本已下架", "No longer available"),
                                        color = MaterialTheme.colorScheme.error,
                                    )
                                Text(
                                    "v${row.number}  ·  " +
                                        android.text.format.Formatter.formatFileSize(
                                            context,
                                            sizes[row.version] ?: 0,
                                        ),
                                    color = muted(),
                                    fontSize = 13.sp,
                                )
                                HorizontalDivider()
                            }
                        }
                        1 -> {
                            if (owner == null)
                                item {
                                    EmptyLibrary(tr("登录后查看收藏线路", "Sign in to view favorites"), "")
                                    if (onProfile != null)
                                        Button(onProfile, Modifier.fillMaxWidth()) {
                                            Text(tr("登录", "Sign in"))
                                        }
                                }
                            else {
                                if (loading)
                                    item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
                                if (failed)
                                    item {
                                        TextButton({ retry++ }) { Text(tr("加载失败，重试", "Retry")) }
                                    }
                                if (!loading && !failed && favoriteRows.isEmpty())
                                    item {
                                        EmptyLibrary(
                                            tr("还没有收藏", "No saved routes"),
                                            tr(
                                                "在线路详情收藏，方便下次查找。",
                                                "Tap the heart on a route to save it.",
                                            ),
                                        )
                                    }
                                items(favoriteRows, key = { it.text("route_id") }) { item ->
                                    val row =
                                        remember(item) {
                                            runCatching { Route(item.getJSONObject("route")) }
                                                .getOrNull()
                                        }
                                    if (row != null)
                                        RouteRow(row, { open = row }) {
                                            Favorite(row, onProfile) { saved ->
                                                if (!saved) favoriteRows = favoriteRows - item
                                            }
                                        }
                                    else
                                        Row(verticalAlignment = Alignment.CenterVertically) {
                                            Text(
                                                tr("该线路已不可访问", "Route unavailable"),
                                                Modifier.weight(1f),
                                            )
                                            TextButton({
                                                scope.launch(
                                                    cn.zhaodk.hiking.core.AccountScope(owner)
                                                ) {
                                                    runCatching {
                                                            Api.delete(
                                                                "hiking/me/favorites/${item.uuid("route_id")}/"
                                                            )
                                                        }
                                                        .onSuccess {
                                                            favoriteRows = favoriteRows - item
                                                        }
                                                        .onFailure {
                                                            context.message(
                                                                tr(
                                                                    "取消收藏失败",
                                                                    "Could not remove favorite",
                                                                )
                                                            )
                                                        }
                                                }
                                            }) {
                                                Text(tr("取消收藏", "Remove"))
                                            }
                                        }
                                    HorizontalDivider()
                                }
                                if (cursor.isNotEmpty())
                                    item {
                                        TextButton(
                                            { scope.launch { loadFavorites(true) } },
                                            enabled = !loading,
                                        ) {
                                            Text(tr("加载更多", "Load more"))
                                        }
                                    }
                            }
                        }
                        2 -> {
                            if (bookmarks.isEmpty())
                                item {
                                    EmptyLibrary(
                                        tr("暂无收藏地点", "No saved places"),
                                        tr(
                                            "在地点详情页轻点收藏按钮，即可保存到本机。",
                                            "Tap the heart on a place to save it on this device.",
                                        ),
                                    )
                                }
                            items(bookmarks, key = { it.id }) { item ->
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Icon(Icons.Outlined.Terrain, null, tint = pine())
                                    Text(
                                        item.name,
                                        Modifier.weight(1f)
                                            .clickable { place = item }
                                            .padding(16.dp),
                                        fontWeight = FontWeight.Medium,
                                    )
                                    IconButton({
                                        store.toggle(item)
                                        bookmarks = store.savedPlaces()
                                    }) {
                                        Icon(
                                            Icons.Outlined.Favorite,
                                            tr("取消本机收藏", "Remove bookmark"),
                                        )
                                    }
                                }
                                HorizontalDivider()
                            }
                        }
                    }
                }
            }
        }
    }
    delete?.let { item ->
        AlertDialog(
            onDismissRequest = { delete = null },
            title = { Text(tr("删除本机副本？", "Delete local copy?")) },
            text = { Text(item.title + " · v" + item.number) },
            confirmButton = {
                TextButton({
                    delete = null
                    scope.launch {
                        runCatching {
                                withContext(Dispatchers.IO) {
                                    androidx.work.WorkManager.getInstance(context)
                                        .cancelUniqueWork(downloadName(item.version))
                                        .result
                                        .get()
                                }
                                store.remove(item)
                            }
                            .onSuccess { retry++ }
                            .onFailure {
                                context.message(
                                    if (it is ReferenceInUse) rasterError(it)
                                    else tr("删除失败", "Could not delete")
                                )
                            }
                    }
                }) {
                    Text(tr("删除", "Delete"), color = MaterialTheme.colorScheme.error)
                }
            },
            dismissButton = { TextButton({ delete = null }) { Text(tr("取消", "Cancel")) } },
        )
    }
    place?.let { PlaceDetail(it, store, actions, { place = null }, { item -> open = item }) }
    open?.let { RouteDetail(it, store, actions) { open = null } }
}

@Composable
private fun EmptyLibrary(title: String, subtitle: String, offline: Boolean = false) {
    Column(
        Modifier.fillMaxWidth()
            .padding(
                top =
                    if (offline)
                        (with(androidx.compose.ui.platform.LocalDensity.current) {
                                androidx.compose.ui.platform.LocalWindowInfo.current.containerSize
                                    .height
                                    .toDp()
                            } * .5f - 136.dp)
                            .coerceAtLeast(32.dp)
                    else 63.dp,
                bottom = 20.dp,
            ),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Icon(
            if (offline) Icons.Outlined.ArrowCircleDown else Icons.Outlined.BookmarkBorder,
            null,
            Modifier.size(56.dp),
            tint = muted(),
        )
        Text(title, fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
        if (subtitle.isNotBlank()) Text(subtitle, fontSize = 15.sp, color = muted())
    }
}
