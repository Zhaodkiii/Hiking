package cn.zhaodk.hiking.recording

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.List
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.tr
import cn.zhaodk.hiking.explore.MapPin
import cn.zhaodk.hiking.explore.TrailMap
import kotlinx.coroutines.*

@Composable
internal fun HistoryGallery(
    records: List<Hike>,
    owner: String,
    busy: Boolean,
    message: String,
    close: () -> Unit,
    add: () -> Unit,
    open: (Hike) -> Unit,
    actions: () -> Unit,
) {
    val context = LocalContext.current
    val prefs = remember { context.getSharedPreferences("hiking.library", 0) }
    var map by rememberSaveable { mutableStateOf(false) }
    var library by rememberSaveable { mutableStateOf(true) }
    var search by rememberSaveable { mutableStateOf("") }
    var order by rememberSaveable { mutableIntStateOf(0) }
    var sort by rememberSaveable { mutableStateOf(false) }
    var compact by remember { mutableStateOf(prefs.getBoolean("compact", false)) }
    var stars by
        remember(owner) {
            mutableStateOf(prefs.getStringSet("stars.$owner", emptySet()).orEmpty().toSet())
        }
    val names =
        listOf(
            tr("最近更新", "Recent"),
            tr("线路名称", "Route name"),
            tr("距离最长", "Longest"),
            tr("距离最短", "Shortest"),
            tr("爬升最高", "Most ascent"),
            tr("已标星", "Starred"),
        )
    val routes = remember(records, library) { records.filter { it.imported == library } }
    val shown =
        remember(routes, search, order, library, stars) {
            val matched = routes.filter { it.activity.contains(search.trim(), true) }
            when (if (library) order else 0) {
                1 -> matched.sortedBy { it.activity.lowercase() }
                2 -> matched.sortedByDescending { it.totals.meters }
                3 -> matched.sortedBy { it.totals.meters }
                4 -> matched.sortedByDescending { it.totals.ascent }
                5 -> matched.filter { it.id in stars }
                else -> matched
            }
        }
    if (map && library && shown.isNotEmpty()) {
        BackHandler { map = false }
        GalleryMap(shown, open) { map = false }
        return
    }
    Column(
        Modifier.fillMaxSize()
            .background(Color.White)
            .statusBarsPadding()
            .imePadding()
            .navigationBarsPadding()
    ) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            RecTool(
                Icons.Default.ChevronLeft,
                tr("返回", "Back"),
                bg = Color(0xfffafafa),
                action = close,
            )
            Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                Text(tr("我的", "My library"), fontWeight = FontWeight.SemiBold, fontSize = 17.sp)
            }
            RecTool(Icons.Default.Add, tr("导入", "Import"), bg = Color(0xfffafafa)) {
                if (!busy) add()
            }
        }
        Row(
            Modifier.padding(horizontal = 16.dp, vertical = 8.dp)
                .height(32.dp)
                .clip(CircleShape)
                .background(Color(0xffeeeeef))
                .padding(2.dp)
        ) {
            listOf(tr("路线", "Routes"), tr("活动", "Activities")).forEachIndexed { i, label ->
                val selected = library == (i == 0)
                Box(
                    Modifier.weight(1f)
                        .fillMaxHeight()
                        .clip(CircleShape)
                        .background(if (selected) Color.White else Color.Transparent)
                        .clickable { library = i == 0 },
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        label,
                        fontSize = 13.sp,
                        fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal,
                    )
                }
            }
        }
        if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        if (message.isNotEmpty()) Text(message, Modifier.padding(16.dp), color = RedStop)
        LazyColumn(
            Modifier.weight(1f).fillMaxWidth(),
            contentPadding = PaddingValues(horizontal = 18.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(if (library) 24.dp else 10.dp),
        ) {
            if (library && routes.isNotEmpty())
                item {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        TextButton({ sort = true }) {
                            Text(names[order], fontWeight = FontWeight.SemiBold, color = Ink)
                            Icon(Icons.Default.ExpandMore, null, tint = Ink)
                        }
                        Spacer(Modifier.weight(1f))
                        Text(tr("${shown.size} 条线路", "${shown.size} routes"), color = Muted)
                        IconButton({
                            compact = !compact
                            prefs.edit().putBoolean("compact", compact).apply()
                        }) {
                            Icon(
                                if (compact) Icons.Default.ViewAgenda
                                else Icons.AutoMirrored.Filled.List,
                                if (compact) tr("切换到大图", "Large images")
                                else tr("切换到列表", "Compact list"),
                            )
                        }
                    }
                }
            if (shown.isEmpty() && !busy)
                item {
                    Column(
                        Modifier.fillMaxWidth().padding(top = 54.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Icon(
                            if (routes.isNotEmpty()) Icons.Default.Search
                            else if (library) Icons.Outlined.Map else Icons.Default.Hiking,
                            null,
                            Modifier.size(58.dp),
                            tint = Color(0xff89898e),
                        )
                        Spacer(Modifier.height(10.dp))
                        Text(
                            when {
                                !library -> tr("还没有活动", "No activities yet")
                                routes.isEmpty() -> tr("暂无线路", "No routes")
                                else -> tr("没有匹配的线路", "No matching routes")
                            },
                            fontSize = 20.sp,
                            fontWeight = FontWeight.Bold,
                        )
                        if (library)
                            Text(
                                if (routes.isEmpty())
                                    tr(
                                        "轻点右上角 + 导入路线，或从活动中生成。",
                                        "Tap + to import a route or create one from an activity.",
                                    )
                                else tr("试试其他名称。", "Try another name."),
                                color = Color(0xff8e8e93),
                                fontSize = 14.sp,
                            )
                        if (routes.isNotEmpty())
                            TextButton({
                                search = ""
                                order = 0
                            }) {
                                Text(tr("清除筛选", "Clear filter"))
                            }
                    }
                }
            items(shown, key = { it.id }) { hike ->
                if (library)
                    RouteGalleryCard(hike, compact, hike.id in stars, { open(hike) }) {
                        stars = if (hike.id in stars) stars - hike.id else stars + hike.id
                        prefs.edit().putStringSet("stars.$owner", stars).apply()
                    }
                else {
                    Row(
                        Modifier.fillMaxWidth().clickable { open(hike) }.padding(vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Column(Modifier.weight(1f)) {
                            Text(hike.activity, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                            Text(dateText(hike.start), color = Muted)
                        }
                        Icon(Icons.Default.ChevronRight, null, tint = Color.LightGray)
                    }
                    HorizontalDivider()
                }
            }
            if (!library) item { TextButton(actions) { Text(tr("活动管理", "Activity settings")) } }
        }
        if (library && shown.isNotEmpty())
            Button(
                { map = true },
                Modifier.align(Alignment.CenterHorizontally),
                colors = ButtonDefaults.buttonColors(containerColor = Pine),
            ) {
                Icon(Icons.Default.Map, null)
                Spacer(Modifier.width(6.dp))
                Text(tr("地图", "Map"))
            }
        Surface(
            Modifier.fillMaxWidth().padding(horizontal = 28.dp, vertical = 8.dp).height(48.dp),
            shape = CircleShape,
            color = Color(0xfffafafa),
            shadowElevation = 2.dp,
            border = BorderStroke(.5.dp, Color(0x18000000)),
        ) {
            Row(
                Modifier.padding(horizontal = 13.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.Default.Search, null, Modifier.size(21.dp))
                Spacer(Modifier.width(8.dp))
                BasicTextField(
                    search,
                    { search = it },
                    Modifier.weight(1f),
                    singleLine = true,
                    textStyle = TextStyle(fontSize = 17.sp, color = Ink),
                    decorationBox = { inner ->
                        if (search.isEmpty())
                            Text(
                                if (library) tr("搜索路线", "Search routes")
                                else tr("搜索活动", "Search activities"),
                                color = Color(0xff8e8e93),
                                fontSize = 17.sp,
                            )
                        inner()
                    },
                )
                if (search.isNotEmpty())
                    IconButton({ search = "" }) { Icon(Icons.Default.Cancel, tr("清除", "Clear")) }
            }
        }
    }
    if (sort)
        RecSheet(tr("排序", "Sort"), { sort = false }) {
            names.forEachIndexed { i, name ->
                Surface(
                    onClick = {
                        order = i
                        sort = false
                    },
                    shape = RoundedCornerShape(17.dp),
                    color = Color.White,
                    border =
                        BorderStroke(
                            if (i == order) 2.dp else 1.dp,
                            if (i == order) Ink else Color.LightGray,
                        ),
                ) {
                    Row(Modifier.fillMaxWidth().padding(16.dp)) {
                        Text(name, Modifier.weight(1f))
                        if (i == order) Icon(Icons.Default.Check, null)
                    }
                }
            }
        }
}

@Composable
private fun RouteGalleryCard(
    record: Hike,
    compact: Boolean,
    star: Boolean,
    open: () -> Unit,
    toggle: () -> Unit,
) {
    val context = LocalContext.current
    val lines by
        produceState<List<List<Pair<Double, Double>>>>(emptyList(), record.id) {
            value =
                withContext(Dispatchers.IO) {
                    Store.get(context).thumbnail(record.id, record.owner)
                }
        }
    @Composable
    fun preview(modifier: Modifier) {
        Box(modifier.clip(RoundedCornerShape(17.dp)).background(Pine.copy(.1f))) {
            if (lines.isNotEmpty())
                TrailMap(
                    Modifier.fillMaxSize(),
                    lines = lines,
                    fitPadding = if (compact) 10 else 32,
                )
            Box(Modifier.matchParentSize().clickable(onClick = open))
        }
    }
    @Composable
    fun description(modifier: Modifier) {
        Column(modifier, verticalArrangement = Arrangement.spacedBy(5.dp)) {
            Text(
                record.activity,
                fontWeight = FontWeight.SemiBold,
                fontSize = 17.sp,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                "${record.km} km" +
                    if (record.totals.hasElevation) " · ↑ ${record.totals.ascent.toInt()} m"
                    else "",
                color = Muted,
                fontSize = 15.sp,
            )
            if (lines.size > 1) Text(tr("轨迹不完整", "Track has gaps"), fontSize = 12.sp, color = Muted)
            Text(tr("仅本机可见", "On device"), color = Muted, fontSize = 12.sp)
        }
    }
    Box(Modifier.fillMaxWidth().clickable(onClick = open)) {
        if (compact)
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                preview(Modifier.size(98.dp))
                description(Modifier.weight(1f).padding(end = 40.dp))
            }
        else
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                preview(Modifier.fillMaxWidth().aspectRatio(1.5f))
                description(Modifier.fillMaxWidth())
            }
        RecTool(
            if (star) Icons.Default.Favorite else Icons.Outlined.FavoriteBorder,
            if (star) tr("取消标星", "Remove star") else tr("标星", "Star"),
            if (star) Color.Red else Ink,
            modifier = Modifier.align(Alignment.TopEnd).padding(if (compact) 0.dp else 10.dp),
            size = 36,
            action = toggle,
        )
    }
}

@Composable
private fun GalleryMap(shown: List<Hike>, open: (Hike) -> Unit, close: () -> Unit) {
    val context = LocalContext.current
    val geometry by
        produceState<Map<String, List<List<Pair<Double, Double>>>>?>(null, shown) {
            value =
                withContext(Dispatchers.IO) {
                    val store = Store.get(context)
                    val cap = (24_000 / shown.size).coerceIn(24, 512)
                    shown.associate { record ->
                        ensureActive()
                        record.id to store.thumbnail(record.id, record.owner, cap)
                    }
                }
        }
    Box(Modifier.fillMaxSize().background(Mist)) {
        val loaded = geometry
        if (loaded == null) CircularProgressIndicator(Modifier.align(Alignment.Center))
        else {
            val pins =
                remember(loaded) {
                    shown.mapNotNull { item ->
                        loaded[item.id]?.firstOrNull()?.firstOrNull()?.let {
                            MapPin(item.id, it, item.activity, badge = true)
                        }
                    }
                }
            if (pins.isEmpty()) Text(tr("暂无轨迹", "No tracks"), Modifier.align(Alignment.Center))
            else
                TrailMap(
                    Modifier.fillMaxSize(),
                    lines = remember(loaded) { loaded.values.flatten() },
                    pins = pins,
                    onPin = { id -> shown.firstOrNull { it.id == id }?.let(open) },
                )
        }
        RecTool(
            Icons.Default.Close,
            tr("关闭地图", "Close map"),
            modifier = Modifier.statusBarsPadding().padding(16.dp),
            action = close,
        )
    }
}
