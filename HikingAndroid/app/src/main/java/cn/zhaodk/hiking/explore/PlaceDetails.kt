package cn.zhaodk.hiking.explore

import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.NearMe
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.tr
import cn.zhaodk.hiking.social.PlazaPreview
import coil.compose.AsyncImage
import kotlinx.coroutines.CancellationException
import org.json.JSONObject

@Composable
internal fun PlazaDays(destination: String, routeVersion: String?, actions: TrailActions) {
    if (actions.plan == null) return
    PlazaPreview(destination, routeVersion, actions.plan) {
        actions.plan.invoke("plaza:$destination")
    }
}

@Composable
private fun PlaceInformation(place: Place, onBack: () -> Unit) {
    val context = LocalContext.current
    val guide = place.guide
    val visits by
        produceState(emptyList<JSONObject>(), place.id) {
            if (Api.userId != null)
                value =
                    runCatching {
                            Api.get("hiking/me/place-activities/?destination_id=${place.id}").rows()
                        }
                        .getOrDefault(emptyList())
        }
    BackHandler(onBack = onBack)
    Surface(Modifier.fillMaxSize()) {
        Column(Modifier.safeDrawingPadding()) {
            DetailHeader(place.name, onBack)
            LazyColumn(
                contentPadding = PaddingValues(18.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                if (place.json.text("summary").isNotBlank())
                    item { Text(place.json.text("summary")) }
                if (place.photos.isNotEmpty())
                    item {
                        PhotoPages(place.photos.size, Modifier.fillMaxWidth().aspectRatio(1.55f)) {
                            i,
                            large ->
                            AsyncImage(
                                place.photos[i],
                                place.name,
                                Modifier.fillMaxSize(),
                                contentScale = if (large) ContentScale.Fit else ContentScale.Crop,
                            )
                        }
                    }
                if (guide.text("season").isNotBlank())
                    item {
                        SectionTitle(tr("适宜季节", "Best season"))
                        Text(guide.text("season"))
                    }
                if (guide.text("transport").isNotBlank())
                    item {
                        SectionTitle(tr("交通出行", "Getting there"))
                        Text(guide.text("transport"))
                    }
                if (visits.isNotEmpty()) {
                    item { SectionTitle(tr("我在这里的活动", "My hikes here")) }
                    items(visits) { trip ->
                        Text(
                            trip.text("started_at").replace('T', ' ').take(16) +
                                if (trip.isNull("distance_m")) ""
                                else "  ·  %.1f km".format(trip.optDouble("distance_m") / 1000)
                        )
                    }
                }
                for ((key, title) in
                    listOf(
                        "sights" to tr("沿途景观", "Sights"),
                        "services" to tr("周边服务", "Services"),
                    )) {
                    val entries = guide.rows(key)
                    if (entries.isNotEmpty()) {
                        item { SectionTitle(title) }
                        items(entries) { entry ->
                            val point = entry.coords()
                            Row(
                                Modifier.fillMaxWidth().clickable(enabled = point != null) {
                                    point?.let { context.directions(it, entry.text("name")) }
                                },
                                horizontalArrangement = Arrangement.spacedBy(12.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                if (entry.text("photo_url").startsWith("https://"))
                                    AsyncImage(
                                        entry.text("photo_url"),
                                        entry.text("name"),
                                        Modifier.size(84.dp).clip(RoundedCornerShape(12.dp)),
                                        contentScale = ContentScale.Crop,
                                    )
                                Column(Modifier.weight(1f)) {
                                    Text(
                                        entry.text("name"),
                                        fontSize = 17.sp,
                                        fontWeight = FontWeight.SemiBold,
                                    )
                                    Text(entry.text("description"), color = muted())
                                }
                                if (point != null)
                                    Icon(Icons.Outlined.NearMe, tr("到这去", "Directions"))
                            }
                        }
                    }
                }
                if (guide.rows("updates").isNotEmpty()) item { SectionTitle(tr("近期动态", "Updates")) }
                items(guide.rows("updates")) { update ->
                    Text(update.text("date"), color = muted())
                    Text(update.text("title"), fontWeight = FontWeight.Bold)
                    Text(update.text("body"))
                }
            }
        }
    }
}

@Composable
private fun PlaceRoutes(
    place: Place,
    actions: TrailActions,
    open: (Route) -> Unit,
    close: () -> Unit,
) {
    var relation by remember { mutableIntStateOf(0) }
    var difficulty by remember { mutableIntStateOf(0) }
    var length by remember { mutableIntStateOf(0) }
    var duration by remember { mutableIntStateOf(0) }
    var ascent by remember { mutableIntStateOf(0) }
    var nearby by remember { mutableStateOf(place.count == 0 && place.center != null) }
    val lengths = listOf(0, 5, 10, 15, 25)
    val hours = listOf(0, 2, 4, 6, 8)
    val climbs = listOf(0, 300, 500, 1000, 1500)
    val params = buildList {
        if (!nearby) add("relation=" + listOf("all", "start", "via", "end")[relation])
        if (difficulty > 0)
            add("difficulty=" + listOf("", "easy", "moderate", "hard", "expert")[difficulty])
        if (length > 0) add("max_distance_m=" + lengths[length] * 1000)
        if (duration > 0) add("max_duration_s=" + hours[duration] * 3600)
        if (ascent > 0) add("max_ascent_m=" + climbs[ascent])
    }
    val point = place.center
    val url =
        (if (nearby && point != null)
            "hiking/routes/nearby/?lat=${point.first}&lon=${point.second}&radius_m=20000&"
        else "hiking/destinations/${place.id}/routes/?") + params.joinToString("&")
    var rows by remember(url) { mutableStateOf<List<Route>>(emptyList()) }
    var next by remember(url) { mutableStateOf("") }
    var after by remember(url) { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var retry by remember { mutableIntStateOf(0) }
    var failed by remember { mutableStateOf(false) }
    LaunchedEffect(url, after, retry) {
        busy = true
        failed = false
        try {
            val page = Api.get(url + if (after.isNotEmpty()) "&cursor=" + Uri.encode(after) else "")
            rows = (rows + page.rows().map { Route(it) }).distinctBy { it.version }
            next = page.text("next_cursor")
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        } finally {
            busy = false
        }
    }
    BackHandler(onBack = close)
    Surface(Modifier.fillMaxSize()) {
        Column(Modifier.safeDrawingPadding()) {
            DetailHeader(place.name, close)
            if (point != null)
                Box(Modifier.padding(horizontal = 16.dp)) {
                    Segments(
                        listOf(tr("徒步线路", "Trails"), tr("附近起点", "Nearby starts")),
                        if (nearby) 1 else 0,
                    ) {
                        nearby = it == 1
                    }
                }
            Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 10.dp)) {
                if (!nearby)
                    ChoiceMenu(
                        listOf(
                            tr("全部", "All"),
                            tr("起点", "Starts here"),
                            tr("途经", "Passes here"),
                            tr("终点", "Ends here"),
                        ),
                        relation,
                    ) {
                        relation = it
                    }
                ChoiceMenu(
                    listOf(
                        tr("难度", "Difficulty"),
                        tr("简单", "Easy"),
                        tr("中等", "Moderate"),
                        tr("困难", "Hard"),
                        tr("高强度", "Expert"),
                    ),
                    difficulty,
                ) {
                    difficulty = it
                }
                ChoiceMenu(
                    lengths.map { if (it == 0) tr("距离", "Distance") else "≤ $it km" },
                    length,
                ) {
                    length = it
                }
                ChoiceMenu(
                    hours.map { if (it == 0) tr("用时", "Duration") else "≤ $it h" },
                    duration,
                ) {
                    duration = it
                }
                ChoiceMenu(climbs.map { if (it == 0) tr("爬升", "Ascent") else "≤ $it m" }, ascent) {
                    ascent = it
                }
            }
            LazyColumn(
                Modifier.fillMaxSize(),
                contentPadding = PaddingValues(16.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                items(rows, key = { it.version }) { route ->
                    RouteRow(route, { open(route) }) { Favorite(route, actions.profile) }
                    if (nearby)
                        Text(
                            tr("距起点 ", "To start ") +
                                "%.1f km"
                                    .format(route.json.optDouble("start_distance_m", 0.0) / 1000),
                            color = muted(),
                        )
                    HorizontalDivider()
                }
                item {
                    when {
                        busy -> LinearProgressIndicator(Modifier.fillMaxWidth())
                        failed -> TextButton({ retry++ }) { Text(tr("重试", "Retry")) }
                        next.isNotEmpty() ->
                            TextButton({ after = next }) { Text(tr("加载更多", "Load more")) }
                        rows.isEmpty() ->
                            Text(tr("没有符合条件的公开线路。", "No matching public routes."), color = muted())
                    }
                }
            }
        }
    }
}

@Composable
internal fun PlaceDetail(
    initial: Place,
    store: RouteStore,
    actions: TrailActions,
    back: () -> Unit,
    open: (Route) -> Unit,
) {
    val context = LocalContext.current
    var place by remember(initial) { mutableStateOf(initial) }
    var routes by remember(initial) { mutableStateOf<List<Route>>(emptyList()) }
    var boundary by remember(initial) { mutableStateOf<List<List<LatLon>>>(emptyList()) }
    var more by remember { mutableStateOf(false) }
    var all by remember { mutableStateOf(false) }
    var failed by remember { mutableStateOf(false) }
    var loading by remember { mutableStateOf(true) }
    var retry by remember { mutableIntStateOf(0) }
    val room = place.json.text("room_id")
    LaunchedEffect(initial.id, retry) {
        loading = true
        failed = false
        try {
            val row =
                Api.get("hiking/spatial-catalog/?destinations=${initial.id}").rows().firstOrNull()
                    ?: Api.get("hiking/destinations/${initial.id}/")
            place = Place(row)
            val detail = Api.get("hiking/destinations/${place.id}/routes/?relation=all")
            routes = detail.rows().map { Route(it) }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        } finally {
            loading = false
        }
    }
    LaunchedEffect(place) {
        place.json.optJSONObject("boundary_object")?.let {
            runCatching { store.geometry(place.id, it, true) }
                .onSuccess { lines -> boundary = lines }
        }
    }
    BackHandler(onBack = back)
    val list = rememberLazyListState()
    val density = androidx.compose.ui.platform.LocalDensity.current
    val inset = cn.zhaodk.hiking.trailInset()
    val toolbar: @Composable (Boolean) -> Unit = { compact ->
        Row(
            Modifier.fillMaxWidth().padding(top = inset).padding(horizontal = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            RoundAction(Icons.Outlined.ChevronLeft, tr("返回", "Back"), back, 44)
            if (compact)
                Text(
                    place.name,
                    Modifier.weight(1f).padding(horizontal = 10.dp),
                    fontSize = 17.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            else Spacer(Modifier.weight(1f))
            Surface(
                shape = CircleShape,
                color = MaterialTheme.colorScheme.surface.copy(.76f),
                border = BorderStroke(.6.dp, Color.Gray.copy(.36f)),
            ) {
                Row(
                    Modifier.height(44.dp).padding(horizontal = 4.dp),
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    IconButton({
                        context.shareText(
                            listOf(
                                    place.name,
                                    place.json.text("summary"),
                                    place.center
                                        ?.let {
                                            "https://maps.apple.com/?ll=${it.first},${it.second}"
                                        }
                                        .orEmpty(),
                                )
                                .filter { it.isNotBlank() }
                                .joinToString("\n")
                        )
                    }) {
                        Icon(Icons.Outlined.IosShare, tr("分享地点", "Share place"), tint = pine())
                    }
                    PlaceBookmark(place, store)
                }
            }
        }
    }
    Surface(Modifier.fillMaxSize()) {
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val photoHeight = maxOf(inset + 115.dp, minOf(340.dp, maxWidth * .67f))
            val threshold = with(density) { (photoHeight - inset).roundToPx() }
            val compact by
                remember(threshold) {
                    derivedStateOf {
                        list.firstVisibleItemIndex > 0 ||
                            list.firstVisibleItemScrollOffset >= threshold
                    }
                }
            LazyColumn(
                state = list,
                modifier = Modifier.fillMaxSize().navigationBarsPadding(),
                contentPadding = PaddingValues(bottom = 24.dp),
            ) {
                item {
                    Box(Modifier.fillMaxWidth().height(photoHeight)) {
                        val anchors =
                            if (routes.isEmpty())
                                place.center
                                    ?.let { listOf(MapPin(place.id, it, place.name)) }
                                    .orEmpty()
                            else
                                routes.flatMapIndexed { index, route ->
                                    val start = route.preview.firstOrNull()?.firstOrNull()
                                    val end = route.preview.lastOrNull()?.lastOrNull()
                                    listOfNotNull(
                                        start?.let {
                                            MapPin(
                                                route.id,
                                                it,
                                                color = trailTint(index),
                                                waypoint = true,
                                            )
                                        },
                                        end?.let {
                                            MapPin("finish-${route.id}", it, waypoint = true)
                                        },
                                    )
                                }
                        key(place.id, routes.isEmpty(), boundary.isEmpty()) {
                            TrailMap(
                                Modifier.fillMaxSize(),
                                lines = routes.flatMap { it.preview },
                                lineColors =
                                    routes.flatMapIndexed { idx, route ->
                                        route.preview.map { trailTint(idx) }
                                    },
                                reference = if (routes.isEmpty()) boundary else emptyList(),
                                pins = anchors,
                                attributionBottom = 23,
                                fitPadding = 28,
                                onPin = { id ->
                                    routes
                                        .firstOrNull { it.id == id.removePrefix("finish-") }
                                        ?.let(open)
                                },
                            )
                        }
                        if (place.photos.isNotEmpty()) {
                            PhotoPages(
                                place.photos.size,
                                Modifier.align(Alignment.BottomEnd)
                                    .padding(end = 14.dp, bottom = 32.dp)
                                    .size(85.dp, 70.dp)
                                    .border(2.dp, Color.White, RoundedCornerShape(15.dp)),
                            ) { i, large ->
                                AsyncImage(
                                    place.photos[i],
                                    place.name,
                                    Modifier.fillMaxSize(),
                                    contentScale =
                                        if (large) ContentScale.Fit else ContentScale.Crop,
                                )
                            }
                        }
                    }
                    Column(
                        Modifier.fillMaxWidth()
                            .offset(y = (-20).dp)
                            .background(
                                MaterialTheme.colorScheme.surface,
                                RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp),
                            )
                            .padding(horizontal = 18.dp)
                            .padding(top = 14.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Column(
                                Modifier.weight(1f).clickable { more = true },
                                verticalArrangement = Arrangement.spacedBy(4.dp),
                            ) {
                                Text(
                                    place.name,
                                    fontSize = 32.sp,
                                    lineHeight = 39.sp,
                                    fontWeight = FontWeight.Bold,
                                )
                                val elevation = place.guide.text("highest_elevation_m")
                                val region = place.json.text("region_code")
                                val regionName by
                                    produceState("", region) {
                                        if (region.isNotBlank())
                                            value =
                                                runCatching {
                                                        Api.get("hiking/regions/?limit=100")
                                                            .rows()
                                                            .find {
                                                                it.text("region_code") == region
                                                            }
                                                            ?.text("name")
                                                            .orEmpty()
                                                    }
                                                    .getOrDefault("")
                                    }
                                Text(
                                    listOfNotNull(
                                            regionName.ifBlank { region }.ifBlank { null },
                                            elevation
                                                .takeIf { it.isNotBlank() }
                                                ?.let { tr("最高海拔 $it m", "Elevation $it m") },
                                        )
                                        .joinToString(" · "),
                                    color =
                                        if (isSystemInDarkTheme()) muted() else Color(0xff8e8e93),
                                    fontSize = 15.sp,
                                    lineHeight = 20.sp,
                                )
                            }
                            place.center?.let { point ->
                                Row(
                                    Modifier.clip(CircleShape)
                                        .background(pine().copy(.16f))
                                        .clickable { context.directions(point, place.name) }
                                        .heightIn(min = 32.dp)
                                        .padding(horizontal = 13.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Icon(
                                        androidx.compose.material.icons.Icons.Filled.NearMe,
                                        null,
                                        Modifier.size(18.dp),
                                        tint = pine(),
                                    )
                                    Text(
                                        tr("  到这去", "  Directions"),
                                        fontSize = 15.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        color = pine(),
                                    )
                                }
                            }
                        }
                        if (actions.plan != null)
                            Row(
                                Modifier.fillMaxWidth(),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text(
                                    tr("找同行", "Find hiking partners"),
                                    Modifier.weight(1f),
                                    fontWeight = FontWeight.Bold,
                                    fontSize = 26.sp,
                                    lineHeight = 32.sp,
                                )
                                InviteButton(place.id, null, actions)
                            }
                    }
                    PlazaDays(place.id, null, actions)
                    Spacer(Modifier.height(12.dp))
                }
                if (loading) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
                if (failed)
                    item {
                        TextButton({ retry++ }) { Text(tr("加载失败，重试", "Could not load. Retry")) }
                    }

                item {
                    Row(
                        Modifier.fillMaxWidth().padding(horizontal = 18.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            tr("徒步线路", "Trails"),
                            Modifier.weight(1f),
                            fontSize = 26.sp,
                            lineHeight = 32.sp,
                            fontWeight = FontWeight.Bold,
                        )
                        Row(
                            Modifier.clickable { all = true }.heightIn(min = 44.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            val count = maxOf(routes.size, place.count)
                            Text(
                                if (count > 0) tr("全部 $count 条", "All $count")
                                else tr("查看附近起点", "Nearby starts"),
                                color = pine(),
                                fontSize = 15.sp,
                                fontWeight = FontWeight.SemiBold,
                            )
                            Icon(
                                Icons.Outlined.ChevronRight,
                                null,
                                Modifier.size(20.dp),
                                tint = pine(),
                            )
                        }
                    }
                }
                if (routes.isNotEmpty())
                    item {
                        val pages = remember(routes) { routes.chunked(3) }
                        val pager = rememberPagerState { pages.size }
                        HorizontalPager(
                            pager,
                            modifier =
                                Modifier.padding(horizontal = 18.dp)
                                    .padding(top = 12.dp, bottom = 10.dp),
                            contentPadding =
                                PaddingValues(end = if (pages.size > 1) 29.dp else 0.dp),
                            pageSpacing = 16.dp,
                            verticalAlignment = Alignment.Top,
                        ) { index ->
                            Column(
                                Modifier.fillMaxWidth(),
                                verticalArrangement = Arrangement.spacedBy(16.dp),
                            ) {
                                pages[index].forEachIndexed { offset, route ->
                                    Row(
                                        Modifier.fillMaxWidth()
                                            .clickable { open(route) }
                                            .heightIn(min = 52.dp),
                                        verticalAlignment = Alignment.CenterVertically,
                                        horizontalArrangement = Arrangement.spacedBy(13.dp),
                                    ) {
                                        RouteLineSample(
                                            route.preview,
                                            Modifier.size(52.dp)
                                                .background(
                                                    if (isSystemInDarkTheme()) Color(0xff2c2c2e)
                                                    else Color(0xffe5e5ea),
                                                    RoundedCornerShape(12.dp),
                                                ),
                                            Color(trailTint(index * 3 + offset)),
                                        )
                                        Column(
                                            Modifier.weight(1f),
                                            verticalArrangement = Arrangement.spacedBy(5.dp),
                                        ) {
                                            Text(
                                                route.title,
                                                fontSize = 18.sp,
                                                lineHeight = 23.sp,
                                                fontWeight = FontWeight.Bold,
                                                maxLines = 2,
                                                overflow = TextOverflow.Ellipsis,
                                            )
                                            val time =
                                                previewTime(
                                                    route.duration,
                                                    java.util.Locale.getDefault().language == "zh",
                                                )
                                            Text(
                                                route.kilometers +
                                                    if (route.duration > 0)
                                                        tr(" · 约 $time", " · $time")
                                                    else " · ${route.difficulty}",
                                                color =
                                                    MaterialTheme.colorScheme.onSurface.copy(.78f),
                                                fontSize = 16.sp,
                                                lineHeight = 21.sp,
                                                maxLines = 1,
                                                overflow = TextOverflow.Ellipsis,
                                            )
                                            if (
                                                !route.json.optBoolean("demo") &&
                                                    route.json.text("coverage") != "complete"
                                            )
                                                Text(
                                                    tr("部分线路", "Partial route"),
                                                    fontSize = 11.sp,
                                                    lineHeight = 14.sp,
                                                    color = muted(),
                                                )
                                        }
                                        Favorite(route, actions.profile)
                                    }
                                }
                            }
                        }
                        if (pages.size > 1)
                            Row(
                                Modifier.fillMaxWidth().padding(bottom = 20.dp),
                                horizontalArrangement = Arrangement.Center,
                            ) {
                                repeat(pages.size) { index ->
                                    Spacer(
                                        Modifier.padding(horizontal = 3.5.dp)
                                            .size(7.dp)
                                            .background(
                                                if (pager.currentPage == index) Color(0xff006d42)
                                                else Color.Gray.copy(.4f),
                                                CircleShape,
                                            )
                                    )
                                }
                            }
                    }
                else if (!loading && !failed)
                    item {
                        Text(
                            tr("这里暂时没有公开线路。", "No public routes here yet."),
                            Modifier.padding(horizontal = 18.dp),
                            color = muted(),
                        )
                    }
                item {
                    Column(
                        Modifier.padding(horizontal = 18.dp),
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        HorizontalDivider()
                        if (place.json.optBoolean("forecast_available")) Forecast(place.id)
                        val summary = place.json.text("summary")
                        if (summary.isNotBlank())
                            Text(
                                summary,
                                maxLines = 5,
                                overflow = TextOverflow.Ellipsis,
                                color = muted(),
                            )
                        if (place.photos.isNotEmpty()) {
                            SectionTitle(tr("地点相册", "Photos"))
                            PhotoPages(
                                place.photos.size,
                                Modifier.fillMaxWidth().aspectRatio(1.7f),
                            ) { i, large ->
                                AsyncImage(
                                    place.photos[i],
                                    place.name,
                                    Modifier.fillMaxSize(),
                                    contentScale =
                                        if (large) ContentScale.Fit else ContentScale.Crop,
                                )
                            }
                        }
                        if (room.isNotEmpty() && actions.room != null)
                            ActionRow(tr("现场聊天", "Local chat"), Icons.Outlined.Forum) {
                                actions.room.invoke(room)
                            }
                        ActionRow(
                            tr("地点指南与活动", "Place guide and activity"),
                            Icons.Outlined.Explore,
                        ) {
                            more = true
                        }
                    }
                }
            }
            Box(
                Modifier.fillMaxWidth()
                    .background(
                        if (compact) MaterialTheme.colorScheme.surface else Color.Transparent
                    )
            ) {
                toolbar(compact)
            }
        }
    }
    if (more) PlaceInformation(place) { more = false }
    if (all) PlaceRoutes(place, actions, open) { all = false }
}
