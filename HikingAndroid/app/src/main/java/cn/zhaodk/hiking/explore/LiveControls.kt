package cn.zhaodk.hiking.explore

import androidx.compose.foundation.*
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.*
import androidx.compose.ui.text.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.tr
import cn.zhaodk.hiking.social.Portrait
import cn.zhaodk.hiking.social.QuickChat

@Composable
internal fun LiveMapRecordingButton(
    paused: Boolean?,
    preparing: Boolean,
    routeTitle: String?,
    enabled: Boolean = true,
    click: () -> Unit,
) {
    val label = when (paused) {
        true -> tr("查看已暂停的徒步记录", "View paused recording")
        false -> tr("返回徒步记录", "Return to recording")
        null -> if (routeTitle == null) tr("自由记录徒步", "Record a free hike")
            else tr("使用“$routeTitle”记录徒步", "Record using $routeTitle")
    }
    Box(Modifier.size(52.dp).testTag("live.recordHike")) {
        Surface(
            Modifier.fillMaxSize(),
            shape = CircleShape,
            color = if (paused == null) Color(0xff91ff6e) else Color(0xff006d42),
            shadowElevation = 4.dp,
            border = BorderStroke(1.dp, Color.White.copy(.85f)),
        ) {
            IconButton(click, Modifier.fillMaxSize(), enabled = enabled && !preparing) {
                if (preparing) CircularProgressIndicator(Modifier.size(22.dp), color = Color(0xff006d42), strokeWidth = 2.dp)
                else Icon(Icons.Outlined.Hiking, label, Modifier.size(28.dp),
                    tint = if (paused == null) Color(0xff054024) else Color.White)
            }
        }
        if (paused != null) Spacer(
            Modifier.align(Alignment.TopEnd).padding(2.dp).size(12.dp)
                .background(if (paused) Color(0xffff9500) else Color(0xffff3b30), CircleShape)
                .border(2.dp, Color.White, CircleShape)
        )
    }
}

@Composable
internal fun LiveMapControls(
    showTrails: Boolean,
    locating: Boolean,
    located: Boolean,
    layers: () -> Unit,
    locate: () -> Unit,
    toggleRoutes: () -> Unit,
    recenter: () -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(12.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Surface(shape = CircleShape, color = MaterialTheme.colorScheme.surface.copy(.91f),
            border = BorderStroke(.6.dp, Color.Gray.copy(.32f)), shadowElevation = 2.dp) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                IconButton(layers, Modifier.size(46.dp).testTag("live.layers")) {
                    Icon(Icons.Outlined.Layers, tr("地图图层", "Map layers"), tint = pine())
                }
                HorizontalDivider(Modifier.width(30.dp))
                IconButton(locate, Modifier.size(46.dp).testTag("live.locate"), enabled = !locating) {
                    if (locating) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                    else Icon(Icons.Outlined.NearMe, tr("定位到我", "Locate me"), tint = pine())
                }
            }
        }
        Surface(shape = CircleShape, color = Color(0xff04572b),
            border = BorderStroke(1.dp, Color.White), shadowElevation = 3.dp) {
            IconButton(toggleRoutes, Modifier.size(46.dp).testTag("live.toggleRoutes")) {
                Icon(if (showTrails) Icons.Outlined.VisibilityOff else Icons.Outlined.Route,
                    if (showTrails) tr("隐藏线路", "Hide routes") else tr("显示线路", "Show routes"),
                    tint = Color.White)
            }
        }
        if (located) RoundAction(Icons.Outlined.MyLocation,
            if (showTrails) tr("回到线路", "Return to route") else tr("回到地点", "Return to place"), recenter, 46)
    }
}

@Composable
internal fun LiveComments(chat: QuickChat, open: () -> Unit, onProfile: ((String) -> Unit)? = null) {
    val messages = chat.messages
    if (messages.isEmpty()) return
    val list = rememberLazyListState()
    val dragging by list.interactionSource.collectIsDraggedAsState()
    var reviewing by remember(chat) { mutableStateOf(false) }
    var readThrough by remember(chat) { mutableLongStateOf(0) }
    val latest = messages.maxOf { it.optLong("publish_seq") }
    val count = if (reviewing) messages.count { it.optLong("publish_seq") > readThrough } else 0
    LaunchedEffect(dragging, list.isScrollInProgress) {
        if (dragging) reviewing = true
        if (!list.isScrollInProgress && !list.canScrollBackward) reviewing = false
    }
    LaunchedEffect(latest, reviewing) {
        if (messages.any { it.optBoolean("mine") && it.optLong("publish_seq") > readThrough })
            reviewing = false
        if (!reviewing) {
            readThrough = latest
            if (list.canScrollBackward) list.animateScrollToItem(0)
        }
    }
    val window = LocalWindowInfo.current.containerSize
    val height = when {
        window.width > window.height -> 72.dp
        LocalDensity.current.fontScale > 1.4f -> 104.dp
        else -> 184.dp
    }
    val width = with(LocalDensity.current) { (window.width * .76f).toDp() }
    Column(Modifier.widthIn(max = minOf(420.dp, width))) {
        LazyColumn(
            Modifier.heightIn(max = height).testTag("chat.liveComments"),
            state = list,
            reverseLayout = true,
            verticalArrangement = Arrangement.spacedBy(4.dp),
            contentPadding = PaddingValues(top = 12.dp),
        ) {
            items(messages.asReversed(), key = { it.getString("id") }) { msg ->
                val author = msg.optJSONObject("author")
                val mine = msg.optBoolean("mine")
                val name = if (mine) tr("我", "Me") else author?.text("name").orEmpty().ifBlank { tr("徒步者", "Hiker") }
                val identity = if (msg.text("identity") == "offsite") tr(" · 场外", " · Offsite") else ""
                Row(
                    Modifier.animateItem().clip(RoundedCornerShape(17.dp))
                        .background(Color(0xc7131313)).clickable(onClick = open)
                        .padding(start = 9.dp, end = 11.dp, top = 6.dp, bottom = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    Box(Modifier.border(.7.dp, Color.White.copy(.5f), CircleShape).clickable {
                        val id = author?.text("id").orEmpty()
                        if (mine || onProfile == null || id.isBlank()) open() else onProfile(id)
                    }) {
                        Portrait(name, author?.text("avatar_url").orEmpty(), size = 20,
                            look = author?.optJSONObject("avatar_look"))
                    }
                    Text(buildAnnotatedString {
                        withStyle(SpanStyle(Color(0xff94fabc), fontWeight = FontWeight.SemiBold)) { append(name + identity) }
                        append("：" + msg.text("body"))
                    }, color = Color.White, fontSize = 15.sp, lineHeight = 19.sp,
                        maxLines = if (LocalDensity.current.fontScale > 1.4f) 1 else 2, overflow = TextOverflow.Ellipsis)
                }
            }
        }
        if (count > 0) Button({ reviewing = false }, colors = ButtonDefaults.buttonColors(containerColor = Color(0xff035c36))) {
            Icon(Icons.Outlined.ArrowDownward, null, Modifier.size(16.dp))
            Text(tr("$count 条新消息", "$count new messages"), fontSize = 13.sp)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun LiveLayers(
    tile: Int,
    choose: (Int) -> Unit,
    hasRoom: Boolean,
    people: Boolean,
    changePeople: (Boolean) -> Unit,
    comments: Boolean,
    changeComments: (Boolean) -> Unit,
    teams: Boolean,
    changeTeams: (Boolean) -> Unit,
    teamChannel: Boolean = false,
    close: () -> Unit,
) {
    val offline = LocalContext.current.rasterMap().exists()
    val choices = listOf(0 to tr("地形", "Terrain"), 1 to tr("卫星", "Satellite"), 3 to tr("混合", "Hybrid")) +
        if (offline) listOf(2 to tr("离线", "Offline")) else emptyList()
    ModalBottomSheet(onDismissRequest = close, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.navigationBarsPadding().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                Text(tr("地图图层", "Map layers"), fontWeight = FontWeight.Bold, fontSize = 17.sp)
                IconButton(close, Modifier.align(Alignment.CenterStart)) { Icon(Icons.Outlined.Close, tr("关闭", "Close")) }
            }
            MapProviderChoice()
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                choices.forEach { (index, title) ->
                    Column(Modifier.weight(1f).clickable { choose(index) }, horizontalAlignment = Alignment.CenterHorizontally) {
                        val colors = when (index) {
                            1 -> listOf(Color(0xff465845), Color(0xff142839))
                            3 -> listOf(Color(0xff5d7978), Color(0xff183d24))
                            else -> listOf(Color(0xffcfe2bf), Color(0xffa1ca9f))
                        }
                        Column(Modifier.fillMaxWidth().height(80.dp)
                            .background(androidx.compose.ui.graphics.Brush.linearGradient(colors), RoundedCornerShape(10.dp))
                            .then(if (tile == index) Modifier.border(2.5.dp, Color(0xff006d42), RoundedCornerShape(10.dp)) else Modifier),
                            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                            val ink = if (index == 0 || index == 2) Color(0xff123e24) else Color.White
                            Icon(when (index) {
                                1 -> Icons.Outlined.SatelliteAlt
                                3 -> Icons.Outlined.ViewInAr
                                2 -> Icons.Outlined.Download
                                else -> Icons.Outlined.Terrain
                            }, null, tint = ink)
                            Text(title, color = ink, fontSize = 14.sp, fontWeight = FontWeight.Bold)
                        }
                        RadioButton(tile == index, null, Modifier.padding(top = 6.dp))
                    }
                }
            }
            if (hasRoom) Column(Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surfaceVariant.copy(.4f),
                RoundedCornerShape(18.dp)).padding(horizontal = 16.dp, vertical = 6.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Outlined.Group, null)
                    Text(if (teamChannel) tr("队员位置", "Team positions") else tr("现场头像", "Live avatars"), Modifier.weight(1f).padding(start = 10.dp))
                    Switch(people, changePeople)
                }
                HorizontalDivider()
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Outlined.ChatBubbleOutline, null)
                    Text(tr("显示弹幕", "Show comments"), Modifier.weight(1f).padding(start = 10.dp))
                    Switch(comments, changeComments)
                }
            }
            if (!teamChannel) Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(tr("在地图上看附近队伍", "Show nearby teams"))
                    Text(tr("只影响你的地图，不会公开本队", "Only affects your map. Your team remains private."), color = muted(), fontSize = 13.sp)
                }
                Switch(teams, changeTeams)
            }
            Button(close, Modifier.fillMaxWidth().height(50.dp), colors = ButtonDefaults.buttonColors(containerColor = Color(0xff006d42))) {
                Text(tr("完成", "Done"))
            }
            Spacer(Modifier.height(4.dp))
        }
    }
}
