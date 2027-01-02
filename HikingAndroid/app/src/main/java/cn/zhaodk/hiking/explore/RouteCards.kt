package cn.zhaodk.hiking.explore

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import cn.zhaodk.hiking.core.AccountScope
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.tr
import coil.compose.AsyncImage
import kotlin.math.*
import kotlinx.coroutines.*

internal fun Context.directions(point: LatLon, title: String) {
    val coordinates = "${point.first},${point.second}"
    val target = Uri.parse("geo:$coordinates?q=$coordinates(${Uri.encode(title)})")
    runCatching { startActivity(Intent(Intent.ACTION_VIEW, target)) }
        .onFailure { message(tr("未找到可用的地图应用", "No compatible maps app installed")) }
}

internal fun Context.shareText(text: String) {
    startActivity(
        Intent.createChooser(
            Intent(Intent.ACTION_SEND).apply {
                type = "text/plain"
                putExtra(Intent.EXTRA_TEXT, text)
            },
            null,
        )
    )
}

@Composable
internal fun RouteLineSample(lines: List<List<LatLon>>, modifier: Modifier, tint: Color? = null) {
    val points = remember(lines) { lines.flatten() }
    Box(
        modifier
            .clip(RoundedCornerShape(12.dp))
            .background(if (tint == null) Color(0xffe1ecde) else Color.Transparent),
        contentAlignment = Alignment.Center,
    ) {
        if (points.size < 2) Icon(Icons.Outlined.Terrain, null, tint = Color(0xff1e462f))
        else
            Canvas(Modifier.fillMaxSize().padding(9.dp)) {
                val first = points.first()
                val ratio = max(.01, abs(cos(Math.toRadians(first.first))))
                fun x(p: LatLon) = ((p.second - first.second + 540.0) % 360.0 - 180.0) * ratio
                val west = points.minOf(::x)
                val east = points.maxOf(::x)
                val south = points.minOf { it.first }
                val north = points.maxOf { it.first }
                val scale =
                    min(
                        size.width / max(.00001, east - west),
                        size.height / max(.00001, north - south),
                    )
                val colors =
                    listOf(
                        Color(0xff087d50),
                        Color(0xff2378d4),
                        Color(0xffd57726),
                        Color(0xff8a64cc),
                    )
                lines.forEachIndexed { index, line ->
                    val path = Path()
                    line.forEachIndexed { i, p ->
                        val px = (center.x + (x(p) - (east + west) / 2) * scale).toFloat()
                        val py = (center.y + ((north + south) / 2 - p.first) * scale).toFloat()
                        if (i == 0) path.moveTo(px, py) else path.lineTo(px, py)
                    }
                    val strokeColor = tint ?: colors[index % colors.size]
                    drawPath(
                        path,
                        strokeColor,
                        style =
                            Stroke(
                                2.25.dp.toPx(),
                                cap = androidx.compose.ui.graphics.StrokeCap.Round,
                                join = androidx.compose.ui.graphics.StrokeJoin.Round,
                            ),
                    )
                    if (line.firstOrNull() == first) {
                        val point =
                            Offset(
                                (center.x + (x(first) - (east + west) / 2) * scale).toFloat(),
                                (center.y + ((north + south) / 2 - first.first) * scale).toFloat(),
                            )
                        drawCircle(Color.White, 3.dp.toPx(), point)
                        drawCircle(strokeColor, 3.dp.toPx(), point, style = Stroke(1.5.dp.toPx()))
                    }
                }
            }
    }
}

@Composable
internal fun RouteRow(route: Route, click: () -> Unit, trailing: (@Composable () -> Unit)? = null) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = 58.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            Modifier.weight(1f).clickable(onClick = click).padding(vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            RouteLineSample(route.preview, Modifier.size(48.dp))
            Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                Text(
                    route.title,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    fontSize = 16.sp,
                    fontWeight = FontWeight.SemiBold,
                )
                Text(route.summary, color = muted(), fontSize = 14.sp, lineHeight = 18.sp)
                if (route.json.optBoolean("demo"))
                    Text(tr("示意线路", "Demo route"), color = Color(0xff9e7437), fontSize = 12.sp)
            }
        }
        trailing?.invoke()
    }
}

@Composable
internal fun PlaceBookmark(place: Place, store: RouteStore) {
    var saved by remember(place.id, store) { mutableStateOf(store.bookmarked(place.id)) }
    IconButton({
        store.toggle(place)
        saved = store.bookmarked(place.id)
    }) {
        Icon(
            if (saved) Icons.Outlined.Favorite else Icons.Outlined.FavoriteBorder,
            if (saved) tr("取消本机收藏", "Remove bookmark") else tr("收藏到本机", "Save place"),
            tint = if (saved) Color(0xffc84753) else pine(),
        )
    }
}

@Composable
internal fun Favorite(
    route: Route,
    onLogin: (() -> Unit)? = null,
    changed: ((Boolean) -> Unit)? = null,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val owner = Api.userId?.takeUnless { Api.guest }
    val path = "hiking/me/favorites/${route.id}/"
    var saved by remember(route.id, owner) { mutableStateOf<Boolean?>(null) }
    var busy by remember { mutableStateOf(false) }
    LaunchedEffect(route.id, owner) {
        if (owner != null) {
            runCatching { Api.get(path).getBoolean("is_favorite") }
                .onSuccess { if (!busy) saved = it }
        }
    }
    IconButton(
        {
            if (owner == null) {
                if (onLogin != null) onLogin()
                else context.message(tr("登录后可收藏线路", "Sign in to save routes"))
            } else
                scope.launch(AccountScope(owner)) {
                    busy = true
                    try {
                        val previous = saved ?: Api.get(path).getBoolean("is_favorite")
                        if (previous) Api.delete(path) else Api.put(path)
                        saved = !previous
                        changed?.invoke(!previous)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        context.message(tr("收藏更新失败，请重试", "Could not update favorites"))
                    } finally {
                        busy = false
                    }
                }
        },
        enabled = !busy,
    ) {
        Icon(
            if (saved == true) Icons.Outlined.Bookmark else Icons.Outlined.BookmarkBorder,
            if (saved == true) tr("取消收藏", "Remove favorite") else tr("收藏线路", "Save route"),
            tint = if (saved == true) Color(0xffc84753) else pine(),
        )
    }
}

@Composable
internal fun RoutePhoto(store: RouteStore, route: Route, index: Int, large: Boolean) {
    val item = route.photos[index]
    var model by remember(route.version, item, large) { mutableStateOf<ByteArray?>(null) }
    var failed by remember(route.version, item, large) { mutableStateOf(false) }
    LaunchedEffect(route.version, item, large) {
        if (large) model = runCatching { store.photo(route, item, false) }.getOrNull()
        runCatching { store.photo(route, item, large) }
            .onSuccess { model = it }
            .onFailure { failed = true }
    }
    if (model != null)
        AsyncImage(
            model,
            route.title,
            Modifier.fillMaxSize(),
            contentScale = if (large) ContentScale.Fit else ContentScale.Crop,
        )
    else if (failed) RouteLineSample(route.preview, Modifier.fillMaxSize())
    else CircularProgressIndicator(Modifier.size(22.dp))
}

@Composable
internal fun PhotoPages(
    count: Int,
    modifier: Modifier,
    open: (() -> Unit)? = null,
    initial: Int = 0,
    image: @Composable (Int, Boolean) -> Unit,
) {
    if (count <= 0) return
    var preview by remember { mutableStateOf<Int?>(null) }
    val pager = rememberPagerState(initial.coerceIn(0, count - 1)) { count }
    LaunchedEffect(initial) { if (initial in 0 until count) pager.scrollToPage(initial) }
    Box(modifier.clip(RoundedCornerShape(16.dp)).background(Color.Gray.copy(.11f))) {
        HorizontalPager(pager, modifier = Modifier.fillMaxSize()) { page ->
            Box(
                Modifier.fillMaxSize().clickable { if (open == null) preview = page else open() },
                contentAlignment = Alignment.Center,
            ) {
                image(page, false)
            }
        }
        if (count > 1)
            Text(
                "${pager.currentPage + 1} / $count",
                fontSize = 12.sp,
                color = Color.White,
                modifier =
                    Modifier.align(Alignment.BottomStart)
                        .padding(10.dp)
                        .background(Color.Black.copy(.48f), CircleShape)
                        .padding(horizontal = 8.dp, vertical = 2.dp),
            )
    }
    preview?.let { start ->
        Dialog(
            onDismissRequest = { preview = null },
            properties = DialogProperties(usePlatformDefaultWidth = false),
        ) {
            val full = rememberPagerState(start.coerceIn(0, count - 1)) { count }
            var zoom by remember(full.currentPage) { mutableFloatStateOf(1f) }
            var pan by remember(full.currentPage) { mutableStateOf(Offset.Zero) }
            Box(Modifier.fillMaxSize().background(Color.Black)) {
                HorizontalPager(
                    full,
                    userScrollEnabled = zoom <= 1f,
                    modifier = Modifier.fillMaxSize(),
                ) { page ->
                    Box(
                        Modifier.fillMaxSize()
                            .pointerInput(page) {
                                detectTransformGestures { _, delta, scale, _ ->
                                    zoom = (zoom * scale).coerceIn(1f, 6f)
                                    pan = if (zoom == 1f) Offset.Zero else pan + delta
                                }
                            }
                            .graphicsLayer {
                                if (page == full.currentPage) {
                                    scaleX = zoom
                                    scaleY = zoom
                                    translationX = pan.x
                                    translationY = pan.y
                                }
                            },
                        contentAlignment = Alignment.Center,
                    ) {
                        image(page, true)
                    }
                }
                Row(
                    Modifier.fillMaxWidth().statusBarsPadding().padding(12.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        "${full.currentPage + 1} / $count",
                        Modifier.weight(1f),
                        color = Color.White,
                    )
                    IconButton({ preview = null }) {
                        Icon(Icons.Outlined.Close, tr("关闭", "Close"), tint = Color.White)
                    }
                }
            }
        }
    }
}

@Composable
internal fun RouteGallery(
    route: Route,
    store: RouteStore,
    modifier: Modifier,
    open: (() -> Unit)? = null,
) {
    PhotoPages(route.photos.size, modifier, open) { index, large ->
        RoutePhoto(store, route, index, large)
    }
}

@Composable
internal fun GroupCard(
    group: Group,
    store: RouteStore,
    actions: TrailActions,
    openRoute: (Route) -> Unit,
    openPlace: (Place) -> Unit,
    map: () -> Unit,
    compact: Boolean,
) {
    val place = group.place
    val single = group.routes.singleOrNull()
    var expanded by remember(group.id) { mutableStateOf(false) }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (single != null) {
            if (!compact)
                Box(Modifier.fillMaxWidth().aspectRatio(1.5f).clip(RoundedCornerShape(16.dp))) {
                    if (single.photos.isNotEmpty()) {
                        RouteGallery(single, store, Modifier.fillMaxSize()) { openRoute(single) }
                        RouteLineSample(
                            single.preview,
                            Modifier.align(Alignment.BottomEnd)
                                .padding(14.dp)
                                .size(62.dp)
                                .border(2.dp, Color.White, RoundedCornerShape(13.dp))
                                .clickable(onClick = map),
                        )
                    } else
                        RouteLineSample(
                            single.preview,
                            Modifier.fillMaxSize().clickable(onClick = map),
                        )
                }
            if (compact)
                RouteRow(single, { openRoute(single) }) {
                    IconButton(map) { Icon(Icons.Outlined.Map, tr("在地图查看", "View map")) }
                }
            else {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        single.title,
                        Modifier.weight(1f).clickable { openRoute(single) },
                        fontSize = 20.sp,
                        fontWeight = FontWeight.Bold,
                    )
                    Favorite(single, actions.profile)
                }
                if (place != null)
                    Text(
                        place.name + "  ›",
                        Modifier.clickable { openPlace(place) },
                        color = pine(),
                    )
                Text(single.summary, color = muted(), fontSize = 15.sp)
            }
        } else if (place != null) {
            if (!compact) {
                val cover = Modifier.fillMaxWidth().height(205.dp).clip(RoundedCornerShape(16.dp))
                if (place.photos.isEmpty())
                    RouteLineSample(
                        group.routes.flatMap { it.preview },
                        cover.clickable(onClick = map),
                    )
                else
                    PhotoPages(place.photos.size, cover, { openPlace(place) }) { i, _ ->
                        AsyncImage(
                            place.photos[i],
                            place.name,
                            Modifier.fillMaxSize(),
                            contentScale = ContentScale.Crop,
                        )
                    }
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f).clickable { openPlace(place) }) {
                    Text(place.name + "  ›", fontSize = 20.sp, fontWeight = FontWeight.Bold)
                    Text(place.json.text("region_code"), color = muted(), fontSize = 14.sp)
                }
                if (group.routes.isNotEmpty())
                    TextButton({ expanded = !expanded }) {
                        Text(tr("${group.routes.size} 条线路", "${group.routes.size} routes"))
                        Icon(
                            if (expanded) Icons.Outlined.ExpandLess else Icons.Outlined.ExpandMore,
                            null,
                        )
                    }
                if (compact) IconButton(map) { Icon(Icons.Outlined.Map, tr("在地图查看", "View map")) }
                else PlaceBookmark(place, store)
            }
            if (group.routes.isEmpty()) {
                if (place.json.text("summary").isNotBlank())
                    Text(place.json.text("summary"), maxLines = 2, color = muted())
                val context = LocalContext.current
                place.center?.let { point ->
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button({ context.directions(point, place.name) }, Modifier.weight(1f)) {
                            Text(tr("导航前往", "Directions"))
                        }
                        OutlinedButton({ openPlace(place) }, Modifier.weight(1f)) {
                            Text(tr("附近线路", "Nearby"))
                        }
                    }
                }
            } else if (expanded) {
                val pages = group.routes.chunked(3)
                val state = rememberPagerState { pages.size }
                HorizontalPager(state) { i ->
                    Column {
                        pages[i].forEach { item ->
                            RouteRow(item, { openRoute(item) }) { Favorite(item, actions.profile) }
                        }
                    }
                }
                if (pages.size > 1)
                    Text(
                        "${state.currentPage + 1} / ${pages.size}",
                        Modifier.align(Alignment.CenterHorizontally),
                        color = muted(),
                    )
            }
        }
    }
}

@Composable
internal fun PreviewCard(
    group: Group,
    store: RouteStore,
    openRoute: (Route) -> Unit,
    openPlace: (Place) -> Unit,
    close: () -> Unit,
    focus: (Route) -> Unit,
    actions: TrailActions,
) {
    val place = group.place
    val single = group.routes.singleOrNull()
    Column(
        Modifier.padding(horizontal = 16.dp)
            .padding(bottom = 8.dp)
            .heightIn(max = 340.dp)
            .verticalScroll(rememberScrollState()),
        verticalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (place != null)
                Text(
                    place.name + "  ›",
                    Modifier.weight(1f).clickable { openPlace(place) },
                    color = pine(),
                    fontWeight = FontWeight.Bold,
                )
            else Spacer(Modifier.weight(1f))
            if (place != null) {
                val room by
                    produceState("", place.id) {
                        value = place.json.text("room_id")
                        if (value.isBlank())
                            value =
                                runCatching {
                                        Api.get("hiking/spatial-catalog/?destinations=${place.id}")
                                            .rows()
                                            .single { it.text("id") == place.id }
                                            .text("room_id")
                                    }
                                    .getOrDefault("")
                    }
                if (room.isNotBlank()) {
                    IconButton({
                        if (Api.userId == null || Api.guest) actions.profile?.invoke()
                        else actions.plan?.invoke("place-map:$room")
                    }) {
                        Icon(Icons.Outlined.Groups, tr("现场地图", "Live map"))
                    }
                    IconButton({
                        if (Api.userId == null || Api.guest) actions.profile?.invoke()
                        else actions.room?.invoke(room)
                    }) {
                        Icon(Icons.Outlined.Forum, tr("现场聊天", "Local chat"))
                    }
                }
                if (single == null) PlaceBookmark(place, store)
            }
            IconButton(close, Modifier.size(36.dp)) {
                Icon(Icons.Outlined.Close, tr("关闭预览", "Close preview"))
            }
        }
        if (single != null) {
            val metadata by
                produceState(single, single.version) {
                    delay(150)
                    runCatching { store.route(single) }.onSuccess { value = it }
                }
            if (metadata.photos.isNotEmpty())
                RouteGallery(metadata, store, Modifier.fillMaxWidth().aspectRatio(2.2f))
            RouteRow(metadata, { openRoute(metadata) }) { Favorite(metadata, actions.profile) }
        } else if (place != null) {
            if (place.photos.isNotEmpty())
                PhotoPages(place.photos.size, Modifier.fillMaxWidth().height(82.dp)) { i, large ->
                    AsyncImage(
                        place.photos[i],
                        place.name,
                        Modifier.fillMaxSize(),
                        contentScale = if (large) ContentScale.Fit else ContentScale.Crop,
                    )
                }
            if (group.routes.isEmpty())
                Text(place.json.text("summary"), maxLines = 2, color = muted())
            group.routes.take(3).forEach { route ->
                RouteRow(route, { focus(route) }) { Favorite(route, actions.profile) }
            }
            if (group.routes.size > 3)
                TextButton({ openPlace(place) }) {
                    Text(tr("查看全部 ${group.routes.size} 条线路", "See all ${group.routes.size} routes"))
                }
        }
    }
}

/** Separate result rows keep the detail action and the map action unambiguous. */
@Composable
internal fun SearchResultRow(group: Group, term: String, open: () -> Unit, map: () -> Unit) {
    val place = group.place
    val route = group.routes.firstOrNull()
    val title = place?.name ?: route?.title.orEmpty()
    val match = title.indexOf(term, ignoreCase = true)
    val accent = pine()
    Row(
        Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        Row(
            Modifier.weight(1f).clickable(onClick = open).padding(vertical = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            val thumb = Modifier.size(60.dp).clip(RoundedCornerShape(12.dp))
            when {
                route != null -> RouteLineSample(route.preview, thumb)
                place?.photos?.firstOrNull() != null ->
                    AsyncImage(place.photos.first(), null, thumb, contentScale = ContentScale.Crop)
                else -> Box(thumb.background(accent.copy(alpha = .09f)), contentAlignment = Alignment.Center) {
                    Icon(Icons.Outlined.Landscape, null, tint = accent)
                }
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(
                    androidx.compose.ui.text.buildAnnotatedString {
                        append(title)
                        if (match >= 0 && term.isNotEmpty()) addStyle(
                            androidx.compose.ui.text.SpanStyle(color = accent, fontWeight = FontWeight.Bold),
                            match, match + term.length,
                        )
                    },
                    fontWeight = FontWeight.Medium, fontSize = 17.sp, maxLines = 2, overflow = TextOverflow.Ellipsis,
                )
                val subtitle = if (place != null) tr("${place.count} 条线路", "${place.count} routes") else route?.summary.orEmpty()
                Text(subtitle, fontSize = 14.sp, color = muted(), maxLines = 1, overflow = TextOverflow.Ellipsis)
                val caption = place?.json?.text("summary") ?: route?.placeName.orEmpty()
                if (caption.isNotBlank() && !title.contains(caption)) {
                    Text(caption, fontSize = 13.sp, color = muted(), maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
        if (group.point != null) IconButton(map) {
            Icon(Icons.Outlined.Map, tr("在地图上查看 $title", "Show $title on map"), tint = accent)
        }
    }
}

@Composable
internal fun SearchPreview(route: Route, open: () -> Unit, close: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(Modifier.weight(1f).clickable(onClick = open), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(route.title, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(route.summary, color = muted(), fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Text(tr("查看详情", "Details"), color = pine(), fontSize = 15.sp)
        }
        IconButton(close) { Icon(Icons.Outlined.Cancel, tr("返回结果", "Back to results"), tint = muted()) }
    }
}
