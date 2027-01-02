package cn.zhaodk.hiking.explore

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.location.LocationManager
import android.net.Uri
import android.widget.Toast
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalWindowInfo
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.*
import androidx.core.content.ContextCompat
import androidx.core.location.LocationManagerCompat
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.MapRecordingEntry
import cn.zhaodk.hiking.core.tr
import cn.zhaodk.hiking.recording.HistoryScreen
import cn.zhaodk.hiking.recording.Store
import kotlin.coroutines.resume
import kotlin.math.roundToInt
import kotlinx.coroutines.*
import org.json.JSONArray
import org.json.JSONObject

private fun Context.canLocate() =
    listOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)
        .any { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

@SuppressLint("MissingPermission")
internal suspend fun Context.currentPosition(): LatLon? =
    withTimeoutOrNull(14_000L) {
        if (!canLocate()) return@withTimeoutOrNull null
        val manager = getSystemService(LocationManager::class.java) ?: return@withTimeoutOrNull null
        val enabled = manager.getProviders(true)
        val preferred =
            listOf("fused", LocationManager.NETWORK_PROVIDER, LocationManager.GPS_PROVIDER).filter {
                it in enabled
            }
        if (preferred.isEmpty()) return@withTimeoutOrNull null
        suspendCancellableCoroutine { continuation ->
            val cancellation = preferred.map { android.os.CancellationSignal() }
            continuation.invokeOnCancellation { cancellation.forEach { it.cancel() } }
            var pending = preferred.size
            preferred.forEachIndexed { index, provider ->
                try {
                    LocationManagerCompat.getCurrentLocation(
                        manager,
                        provider,
                        cancellation[index],
                        ContextCompat.getMainExecutor(this@currentPosition),
                    ) { fix ->
                        pending--
                        if (continuation.isActive && (fix != null || pending == 0)) {
                            continuation.resume(fix?.let { it.latitude to it.longitude })
                            cancellation.forEach { it.cancel() }
                        }
                    }
                } catch (_: RuntimeException) {
                    if (--pending == 0 && continuation.isActive) continuation.resume(null)
                }
            }
        }
    }

internal fun Context.message(value: String) = Toast.makeText(this, value, Toast.LENGTH_SHORT).show()

internal data class TrailActions(
    val record: (List<LatLon>) -> Unit,
    val room: ((String) -> Unit)?,
    val plan: ((String) -> Unit)?,
    val profile: (() -> Unit)?,
    val mapRecord: ((MapRecordingEntry) -> Unit)? = null,
)

@Composable
fun ExploreScreen(
    onRecord: (List<LatLon>) -> Unit,
    onProfile: () -> Unit,
    onRoom: (String) -> Unit,
    onPlan: (String) -> Unit,
    onChrome: (Boolean) -> Unit,
    onMapRecord: ((MapRecordingEntry) -> Unit)? = null,
    initialDestinationId: String? = null,
    onExitLive: (() -> Unit)? = null,
) {
    val context = LocalContext.current
    val density = LocalDensity.current.density
    val display = LocalWindowInfo.current.containerSize
    val displayWidth = (display.width / density).roundToInt()
    val displayHeight = (display.height / density).roundToInt()
    val owner = Api.userId.orEmpty()
    val source = remember(owner) { RouteStore(context) }
    LaunchedEffect(source) { source.reconcile() }
    val actions = TrailActions(onRecord, onRoom, onPlan, onProfile, onMapRecord)
    if (initialDestinationId != null) {
        DestinationMapPage(initialDestinationId, source, actions, onChrome) { onExitLive?.invoke() }
        return
    }
    val prefs =
        remember(owner) {
            context.getSharedPreferences("search-${Api.baseUrl.hashCode()}-$owner", 0)
        }
    val focusManager = LocalFocusManager.current
    var region by remember(owner) { mutableStateOf(prefs.getString("region", "").orEmpty()) }
    var regionName by
        remember(owner) { mutableStateOf(prefs.getString("regionName", "").orEmpty()) }
    var pickRegion by remember { mutableStateOf(false) }
    var fitRegion by
        remember(owner) {
            mutableStateOf(
                region.isNotEmpty() &&
                    System.currentTimeMillis() - prefs.getLong("date", 0L) !in 0..86_400_000L
            )
        }
    var stop by rememberSaveable { mutableStateOf(Stop.Map) }
    var beforeSearch by rememberSaveable { mutableStateOf(Stop.Map) }
    var requestInput by rememberSaveable { mutableStateOf(false) }
    var search by rememberSaveable { mutableStateOf(false) }
    var term by rememberSaveable { mutableStateOf("") }
    var history by
        remember(owner) {
            val values =
                runCatching { JSONArray(prefs.getString("history", "[]")) }
                    .getOrDefault(JSONArray())
            mutableStateOf(List(values.length()) { values.optString(it) })
        }
    fun saveHistory(values: List<String>) {
        history = values
        prefs.edit().putString("history", JSONArray(values).toString()).apply()
    }
    fun commitSearch() {
        val text = term.trim()
        if (text.isNotEmpty()) saveHistory((listOf(text) + history).distinct().take(20))
        focusManager.clearFocus()
    }
    var selected by remember(owner) { mutableStateOf<Group?>(null) }
    var parent by remember(owner) { mutableStateOf<Group?>(null) }
    var choices by remember(owner) { mutableStateOf<List<Group>>(emptyList()) }
    var place by remember(owner) { mutableStateOf<Place?>(null) }
    var route by remember(owner) { mutableStateOf<Route?>(null) }
    var saved by remember { mutableStateOf(false) }
    var activityHistory by remember { mutableStateOf(false) }
    var distance by rememberSaveable { mutableStateOf(Distance.All) }
    var layer by rememberSaveable { mutableStateOf(Layer.Mixed) }
    var scopeLayer by remember { mutableStateOf(Layer.Mixed) }
    var ordering by remember { mutableIntStateOf(0) }
    var tile by rememberSaveable { mutableIntStateOf(0) }
    var view by remember { mutableStateOf<MapViewport?>(null) }
    var bound by remember { mutableStateOf<MapViewport?>(null) }
    var manualMove by remember { mutableStateOf(false) }
    var mapLimit by remember { mutableDoubleStateOf(19.0) }
    var focus by
        remember(owner) {
            val age = System.currentTimeMillis() - prefs.getLong("date", 0L)
            val center =
                prefs.getFloat("lat", 35f).toDouble() to prefs.getFloat("lon", 104f).toDouble()
            mutableStateOf(
                if (age in 0..86_400_000L && center.valid())
                    MapFocus(center, prefs.getFloat("zoom", 3f).toDouble())
                else null
            )
        }
    // Resolve once per account. Any touch, explicit navigation or saved camera wins
    // over a delayed location fix and a late map-window response.
    var opening by remember(owner) {
        mutableStateOf(focus == null && region.isBlank() && !search && stop == Stop.Map)
    }
    var homeCamera by remember { mutableStateOf<MapFocus?>(null) }
    var previewCamera by remember { mutableStateOf<MapFocus?>(null) }
    var showNearby by rememberSaveable { mutableStateOf(true) }
    var live by remember(owner) { mutableStateOf<Group?>(null) }
    val nearby = rememberNearbyTeams(showNearby && !search && live == null && place == null && route == null, view) { _, room ->
        onRoom("teammap:$room")
    }
    var position by remember(owner) { mutableStateOf<LatLon?>(null) }
    var locating by remember { mutableStateOf(false) }
    var locateError by remember { mutableStateOf(false) }
    var requested by remember { mutableIntStateOf(0) }
    var refresh by remember { mutableIntStateOf(0) }
    val permission =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
            if (context.canLocate()) requested++ else locateError = true
        }
    fun locate() {
        opening = false
        if (context.canLocate()) requested++
        else {
            context.markLocationRequested()
            permission.launch(
                arrayOf(
                    Manifest.permission.ACCESS_COARSE_LOCATION,
                    Manifest.permission.ACCESS_FINE_LOCATION,
                )
            )
        }
    }
    fun frame(points: List<LatLon>, bottom: Int = 238, maxZoom: Double = 16.0) {
        focusBounds(points, displayWidth, displayHeight, bottom, maxZoom)?.let { focus = it }
    }
    fun selectGroup(group: Group) {
        opening = false
        if (group.place != null) {
            choices = emptyList()
            if (search) commitSearch()
            focusManager.clearFocus()
            live = group
            return
        }
        if (search) commitSearch()
        if (selected == null) previewCamera = view?.let { MapFocus(it.center, it.zoom) }
        selected = group
        parent = null
        choices = emptyList()
        focusManager.clearFocus()
        stop = Stop.Map
        val points = group.routes.flatMap { it.preview.flatten() } + listOfNotNull(group.point)
        if (points.isNotEmpty())
            frame(
                points,
                if (search) 234 else if (group.routes.size == 1) 330 else 382,
                if (points.size == 1) 12.0 else 16.0,
            )
    }
    fun closePreview() {
        if (selected != null) focus = previewCamera ?: focus
        if (search && selected != null) stop = Stop.Preview
        selected = parent
        parent = null
        previewCamera = null
    }
    fun reset() {
        opening = false
        parent = null
        selected = null
        focus = MapFocus(35.0 to 104.0, 3.0)
        prefs.edit().remove("date").apply()
    }
    fun closeSearch() {
        if (!search) return
        focus = homeCamera ?: focus
        previewCamera = null
        homeCamera = null
        search = false
        choices = emptyList()
        stop = beforeSearch
        selected = null
        parent = null
        term = ""
        scopeLayer = Layer.Mixed
        bound = null
        focusManager.clearFocus()
    }
    fun openRoute(item: Route) {
        if (search) commitSearch()
        route = item
    }
    fun openPlace(item: Place) {
        if (search) commitSearch()
        place = item
    }
    val browseList = rememberLazyListState()
    val searchList = rememberLazyListState()
    val list = if (search) searchList else browseList
    val hidden =
        live != null || search || place != null || route != null || saved || activityHistory
    LaunchedEffect(hidden) { onChrome(!hidden) }
    DisposableEffect(Unit) { onDispose { onChrome(true) } }
    LaunchedEffect(requested, owner) {
        if (requested == 0 && (focus != null || region.isNotBlank() || !context.canLocate()))
            return@LaunchedEffect
        locating = true
        val fix = context.currentPosition()
        locating = false
        if (fix == null) {
            if (requested != 0) locateError = true
        } else {
            position = fix
            if (requested != 0) {
                closeSearch()
                stop = Stop.Map
                selected = null
            }
            if (requested != 0 || (opening && !manualMove && focus == null && !hidden))
                focus =
                    homeFrame(
                        fix,
                        if (requested == 0) 50_000.0 else 8_000.0,
                        displayWidth,
                        displayHeight,
                        94,
                    )
        }
    }
    LaunchedEffect(focus) { manualMove = false }
    LaunchedEffect(view, owner) {
        val box = view ?: return@LaunchedEffect
        if (!manualMove || search || selected != null || hidden) return@LaunchedEffect
        delay(500)
        if (!manualMove || search || selected != null || hidden) return@LaunchedEffect
        prefs
            .edit()
            .putFloat("lat", box.center.first.toFloat())
            .putFloat("lon", box.center.second.toFloat())
            .putFloat("zoom", box.zoom.toFloat())
            .putLong("date", System.currentTimeMillis())
            .apply()
    }

    val currentLayer = if (search) scopeLayer else layer
    val window = if (fitRegion) Window.world else view?.let { Window.from(it) } ?: Window.world
    val areaParam = if (region.isEmpty()) "" else "&region=${Uri.encode(region)}"
    val query = if (search && term.isNotBlank()) "q=${Uri.encode(term.trim())}&limit=20$areaParam" else ""
    val destinations = key(owner) { rememberPlaceResults(query) }
    // The loaded area can remain on screen while the camera moves. An account or
    // filter change must start with a fresh page, including the pagination cursor.
    val browseFilters = "&distance=${distance.parameter}&layer=${layer.parameter}$areaParam"
    val key =
        when {
            search && term.isBlank() -> ""
            search -> "hiking/routes/?$query"
            else ->
                "hiking/map-window/?${window.query}$browseFilters"
        }
    val browsePage = remember(owner, browseFilters) { mutableStateOf(Discovery()) }
    val searchPage = remember(owner) { mutableStateOf(Discovery()) }
    var data by if (search) searchPage else browsePage
    var busy by remember { mutableStateOf(false) }
    var loadingMore by remember(key) { mutableStateOf(false) }
    var failed by remember(key) { mutableStateOf(false) }
    var cached by remember(key) { mutableStateOf(false) }
    val browseKey = remember(owner, browseFilters) { mutableStateOf("") }
    val searchKey = remember(owner) { mutableStateOf("") }
    var pageKey by if (search) searchKey else browseKey
    var next by remember(owner, key) { mutableStateOf("") }
    LaunchedEffect(owner, key, refresh, next) {
        failed = false
        busy = false
        loadingMore = false
        if (key.isEmpty()) {
            data = Discovery()
            pageKey = key
            return@LaunchedEffect
        }
        val more = next.isNotEmpty()
        // Retain the browsing page and its scroll position while search has its own session.
        if (more) loadingMore = true else busy = pageKey != key
        try {
            if (!more) {
                delay(280)
            }
            val path = key + if (more) "&cursor=${Uri.encode(next)}" else ""
            val result =
                source.page(path, refresh != 0) { old ->
                    currentCoroutineContext().ensureActive()
                    // A stale empty cache entry must not flash between two populated pages.
                    if (!more && (old != Discovery() || data == Discovery())) {
                        data = old
                        pageKey = key
                        cached = true
                    }
                }
            ensureActive()
            data = if (more) data.extend(result).let {
                if (it.cursor == next) it.copy(cursor = "") else it
            } else result
            pageKey = key
            if (fitRegion && !search) {
                val points =
                    result.clusters.map { it.point } +
                        result.places.mapNotNull { it.center } +
                        result.routes.flatMap { it.preview.flatten() }
                if (points.isNotEmpty()) frame(points, 190, 11.0)
                fitRegion = false
            }
            cached = false
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        } finally {
            if (isActive) {
                busy = false
                loadingMore = false
            }
        }
    }
    LaunchedEffect(opening, key, pageKey, locating, busy, focus, hidden, stop) {
        if (!opening) return@LaunchedEffect
        if (hidden || stop != Stop.Map || focus != null || region.isNotBlank() || manualMove) {
            opening = false
            return@LaunchedEffect
        }
        if (locating || busy || pageKey != key) return@LaunchedEffect
        if (window.overview) {
            initialDensityFocus(data, focus, position, manualMove)?.let { focus = it }
        }
        opening = false
    }
    val hits = destinations.items
    val visible = remember(data, pageKey, key, currentLayer, distance, ordering, bound, hits) {
        when {
            search -> searchGroups(hits, if (pageKey == key) data.routes else emptyList(), currentLayer, bound)
            // The drawer checks pageKey before listing rows. Keep map overlays
            // and their hit targets together until the new response replaces them.
            else -> data.groups(currentLayer, distance, ordering)
        }
    }
    // An area filter may exclude every row on the first page. Keep the two cursors independent.
    LaunchedEffect(bound, currentLayer, query, destinations.cursor, destinations.busy) {
        if (bound != null && currentLayer != Layer.Routes && !destinations.busy &&
            !destinations.failed && destinations.cursor.isNotBlank()) destinations.more()
    }
    LaunchedEffect(bound, currentLayer, key, pageKey, data.cursor, loadingMore, failed) {
        if (bound != null && currentLayer != Layer.Places && pageKey == key && !loadingMore &&
            !failed && data.cursor.isNotBlank()) next = data.cursor
    }
    val clusters =
        remember(visible, view?.zoom, selected) {
            if (selected == null) cluster(visible, view?.zoom ?: 3.0) else emptyList()
        }
    val densityPins = remember(data.clusters, view?.zoom) {
        densityBadges(data.clusters, view?.zoom ?: 3.0)
    }
    val palette = remember(owner) { BrowsePalette() }
    val inks = remember(clusters, search, view) {
        if (search) emptyMap() else palette.assign(clusters.mapNotNull { pin ->
            if (view?.containsPoint(pin.point) == false) return@mapNotNull null
            val route = pin.groups.singleOrNull()?.takeIf { it.place == null }?.routes?.singleOrNull()
            route?.version?.let { it to pin.point }
        })
    }
    val pins =
        remember(clusters, densityPins, search, selected, inks) {
            when {
                selected != null -> routeEndpoints(selected?.routes?.singleOrNull()?.preview.orEmpty())
                search -> clusters.map { it.mapPin() }
                else -> densityPins + clusters.map { cluster ->
                    val pin = cluster.mapPin()
                    val version = cluster.groups.singleOrNull()?.routes?.singleOrNull()?.version
                    if (pin.color == null) pin else pin.copy(color = inks[version] ?: pin.color)
                }
            }
        }
    val overlays =
        remember(clusters, selected, search, visible, inks) {
            selected?.routes
                ?: if (search) visible.flatMap { it.routes }
                else
                    clusters.mapNotNull {
                        it.groups
                            .singleOrNull()
                            ?.takeIf { group -> group.place == null }
                            ?.routes
                            ?.singleOrNull()
                            ?.takeIf { route -> route.version in inks }
                    }
        }
    val hitLines = remember(overlays) { overlays.flatMap { item -> item.preview.map { item.version to it } } }
    val paths = remember(overlays) { overlays.flatMap { it.preview } }
    val colors =
        remember(overlays, inks) {
            overlays.flatMap { route -> route.preview.map { inks[route.version] ?: route.color } }
        }
    val searchReady = (scopeLayer == Layer.Routes || !destinations.busy) &&
        (scopeLayer == Layer.Places || pageKey == key || failed)
    LaunchedEffect(key, scopeLayer, searchReady, bound) {
        if (search && searchReady && bound == null && selected == null && visible.isNotEmpty()) {
            frame(
                visible.mapNotNull { it.point } +
                    visible.flatMap { it.routes.flatMap { route -> route.preview.flatten() } },
                280,
            )
        }
    }
    val historyStore = remember { Store.get(context) }
    val revision by historyStore.historyRevision.collectAsState()
    val draft by
        produceState(false, owner, revision) {
            value = withContext(Dispatchers.IO) { historyStore.draft(owner) != null }
        }
    BackHandler(search || selected != null || stop != Stop.Map) {
        when {
            selected != null -> closePreview()
            search -> closeSearch()
            else -> stop = Stop.Map
        }
    }
    if (live == null)
        HomePanel(
            stop,
            {
                stop = it
                if (search && it != Stop.List) focusManager.clearFocus()
                if (it != Stop.Map) {
                    if (search && selected != null) focus = previewCamera ?: focus
                    selected = null
                    previewCamera = null
                }
            },
            search,
            list,
            resetKey = if (search) Triple(key, scopeLayer, bound) else Triple(key, ordering, refresh),
            header = {
                val active = selected
                if (active != null && stop == Stop.Map && !search) {
                    PreviewCard(
                        active,
                        source,
                        ::openRoute,
                        ::openPlace,
                        ::closePreview,
                        {
                            parent = active
                            selected = Group(active.place, listOf(it))
                            frame(it.preview.flatten(), 340)
                        },
                        actions,
                    )
                } else if (search) {
                    SearchBox(
                        term,
                        {
                            term = it
                            bound = null
                            selected = null
                            previewCamera = null
                        },
                        ::closeSearch,
                        { commitSearch(); selected = null; stop = Stop.List },
                        { selected = null; previewCamera = null; stop = Stop.List },
                        scopeLayer,
                        { scopeLayer = it; selected = null; previewCamera = null },
                        requestInput,
                        { requestInput = false },
                    )
                    active?.routes?.singleOrNull()?.let { item ->
                        SearchPreview(item, { openRoute(item) }, ::closePreview)
                    }
                } else {
                    if (draft && stop == Stop.Map)
                        TextButton({ onRecord(emptyList()) }, Modifier.fillMaxWidth()) {
                            Icon(Icons.Outlined.RadioButtonChecked, null)
                            Text(tr("返回录制地图", "Return to recording"))
                        }
                    Row(
                        Modifier.fillMaxWidth()
                            .padding(horizontal = 16.dp)
                            .padding(bottom = 6.dp)
                            .heightIn(min = 46.dp)
                            .clip(CircleShape)
                            .background(
                                if (isSystemInDarkTheme()) Color(0xff2d2d30) else Color(0xffdedee0)
                            )
                            .clickable {
                                homeCamera = view?.let { MapFocus(it.center, it.zoom) }
                                beforeSearch = stop
                                opening = false
                                requestInput = true
                                search = true
                                stop = Stop.List
                            }
                            .padding(horizontal = 16.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        SearchGlyph(if (isSystemInDarkTheme()) muted() else Color(0xff7b7b80))
                        Text(
                            if (!manualMove || window.overview)
                                tr("搜索地点或线路", "Search places or routes")
                            else tr("当前地图范围", "Search map area"),
                            fontSize = 16.5.sp,
                            lineHeight = 22.sp,
                            letterSpacing = 0.sp,
                            color = if (isSystemInDarkTheme()) muted() else Color(0xff7b7b80),
                        )
                    }
                }
            },
            content = { moving ->
                val rows = stableWhileMoving(
                    moving, ResultsSnapshot(visible, data, pageKey == key, busy, failed, cached, loadingMore,
                        destinations.busy, destinations.failed, destinations.cursor.isNotBlank()),
                )
                val retry = {
                    next = ""
                    refresh++
                    Unit
                }
                if (selected == null || search) {
                    LazyColumn(
                        Modifier.fillMaxSize().imePadding(),
                        state = list,
                        overscrollEffect = null,
                        contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 76.dp),
                        verticalArrangement = Arrangement.spacedBy(14.dp),
                    ) {
                        if (search && term.isBlank()) {
                            item {
                                ActionRow(
                                    tr("当前位置", "Current location"),
                                    Icons.Outlined.NearMe,
                                    ::locate,
                                )
                            }
                            item {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(
                                        tr("最近搜索", "Recent searches"),
                                        Modifier.weight(1f),
                                        fontWeight = FontWeight.Bold,
                                    )
                                    if (history.isNotEmpty())
                                        TextButton({ saveHistory(emptyList()) }) {
                                            Text(tr("清空", "Clear all"))
                                        }
                                }
                                if (history.isEmpty())
                                    Text(tr("暂无最近搜索", "No recent searches"), color = muted())
                            }
                            items(history) { value ->
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Text(
                                        value,
                                        Modifier.weight(1f)
                                            .clickable { term = value }
                                            .padding(vertical = 12.dp),
                                    )
                                    IconButton({ saveHistory(history - value) }) {
                                        Icon(Icons.Outlined.Close, tr("删除", "Delete"))
                                    }
                                }
                            }
                        } else if (search) {
                            if (scopeLayer != Layer.Routes) {
                                val places = rows.visible.filter { it.place != null }
                                if (places.isNotEmpty()) item {
                                    Text(tr("地点", "Places"), fontWeight = FontWeight.SemiBold, color = muted())
                                }
                                items(places, key = { it.id }) { group ->
                                    SearchResultRow(group, term.trim(), { openPlace(requireNotNull(group.place)) }) { selectGroup(group) }
                                }
                                if (rows.placesBusy) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
                                else if (rows.placesFailed || rows.morePlaces) item {
                                    TextButton(destinations::more) {
                                        Text(if (rows.placesFailed) tr("重试", "Retry") else tr("加载更多地点", "More places"))
                                    }
                                }
                            }
                            if (scopeLayer != Layer.Places) {
                                val routes = rows.visible.filter { it.place == null }
                                if (routes.isNotEmpty()) item {
                                    Text(tr("线路", "Routes"), fontWeight = FontWeight.SemiBold, color = muted())
                                }
                                items(routes, key = { it.id }) { group ->
                                    SearchResultRow(group, term.trim(), { openRoute(group.routes.single()) }) { selectGroup(group) }
                                }
                                if (rows.busy || rows.loadingMore) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
                                else if (rows.failed || rows.matches && rows.data.cursor.isNotEmpty()) item {
                                    TextButton({
                                        if (rows.failed) refresh++ else next = rows.data.cursor
                                    }) {
                                        Text(if (rows.failed) tr("重试", "Retry") else tr("加载更多线路", "More routes"))
                                    }
                                }
                            }
                            if (rows.visible.isEmpty() && searchReady &&
                                (scopeLayer == Layer.Places || !rows.failed && !rows.loadingMore && rows.data.cursor.isEmpty()) &&
                                (scopeLayer == Layer.Routes || !rows.placesFailed && !rows.morePlaces)) item {
                                Text(tr("当前范围暂无结果", "No results in this area"), color = muted())
                                if (bound != null) TextButton({ bound = null }) { Text(tr("清除范围", "Clear area")) }
                            }
                        } else {
                            if (rows.busy) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
                            if (rows.cached)
                                item {
                                    Text(tr("显示本地缓存", "Showing cached results"), color = muted())
                                }
                            if (rows.failed)
                                item {
                                    TextButton(retry) {
                                        Text(tr("加载失败，重试", "Unable to load. Retry"))
                                    }
                                }
                            if (rows.matches && !rows.busy) {
                                item {
                                    ResultHeader(
                                        rows.visible,
                                        rows.data,
                                        ordering,
                                        { ordering = it },
                                        distance,
                                        { d -> distance = d },
                                    )
                                    if (rows.data.clusters.isNotEmpty())
                                        Text(
                                            tr(
                                                "放大地图或点按聚合标记查看附近线路",
                                                "Zoom in or tap a cluster to see nearby routes",
                                            ),
                                            color = muted(),
                                        )
                                    else if (
                                        rows.visible.isEmpty() && !rows.failed && rows.data.cursor.isBlank()
                                    ) {
                                        Text(
                                            tr("当前范围暂无结果", "No results in this area"),
                                            fontWeight = FontWeight.Bold,
                                        )
                                        TextButton({
                                            distance = Distance.All
                                            layer = Layer.Mixed
                                            scopeLayer = Layer.Mixed
                                            bound = null
                                            reset()
                                        }) {
                                            Text(tr("清除筛选", "Clear filters"))
                                        }
                                    }
                                }
                                items(rows.visible, key = { it.id }) { group ->
                                    GroupCard(
                                        group,
                                        source,
                                        actions,
                                        ::openRoute,
                                        ::openPlace,
                                        {
                                            val single = group.routes.singleOrNull()
                                            selectGroup(if (single != null && layer != Layer.Places)
                                                Group(null, listOf(single)) else group)
                                        },
                                        false,
                                    )
                                }
                                if (rows.data.cursor.isNotEmpty())
                                    item {
                                        TextButton(
                                            {
                                                if (next == rows.data.cursor) refresh++
                                                else next = rows.data.cursor
                                            },
                                            enabled = !rows.loadingMore,
                                        ) {
                                            Text(
                                                if (rows.loadingMore) tr("正在加载", "Loading")
                                                else tr("加载更多", "Load more")
                                            )
                                        }
                                    }
                            }
                            item { HomePlans(actions, refresh, region, moving) }
                            item {
                                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                    Box(Modifier.weight(1f)) {
                                        ActionRow(
                                            tr("记录徒步", "Record"),
                                            Icons.Outlined.Hiking,
                                            { onRecord(emptyList()) },
                                        )
                                    }
                                    Box(Modifier.weight(1f)) {
                                        ActionRow(
                                            tr("活动历史", "History"),
                                            Icons.Outlined.History,
                                            { activityHistory = true },
                                        )
                                    }
                                }
                            }
                            item {
                                ActionRow(
                                    tr("收藏与离线线路", "Saved and offline routes"),
                                    Icons.Outlined.Download,
                                    { saved = true },
                                )
                            }
                            item {
                                TextButton(retry, Modifier.fillMaxWidth()) {
                                    Text(tr("刷新首页", "Refresh"))
                                }
                            }
                        }
                    }
                }
            },
        ) { inset, liveInset ->
            TrailMap(
                Modifier.fillMaxSize(),
                lines = paths,
                lineColors = colors,
                pins = pins + nearby.pins,
                location = position,
                forestLocation = true,
                focus = focus,
                autoFit = false,
                satellite = tile == 1,
                offline = tile == 2,
                onMapReady = { map ->
                    val slop = android.view.ViewConfiguration.get(map.context).scaledTouchSlop
                    var startX = 0f
                    var startY = 0f
                    map.setOnTouchListener { _, event ->
                        when (event.actionMasked) {
                            android.view.MotionEvent.ACTION_DOWN -> {
                                opening = false
                                if (map.isAnimating) map.controller.stopAnimation(false)
                                startX = event.x
                                startY = event.y
                            }
                            android.view.MotionEvent.ACTION_MOVE ->
                                if (
                                    event.pointerCount > 1 ||
                                        kotlin.math.hypot(event.x - startX, event.y - startY) > slop
                                )
                                    manualMove = true
                        }
                        false
                    }
                },
                onWindow = { view = it },
                onZoomLimit = { mapLimit = it },
                animateFocus = true,
                previewStrokes = !search && selected == null,
                onTap = { point ->
                    val hit = closestTrack(point, view?.zoom ?: 3.0, hitLines)
                    val match = hit?.let { id -> visible.firstOrNull { group -> group.routes.any { it.version == id } } }
                    if (hit == null) closePreview()
                    else if (match != null && selected == null) selectGroup(match)
                },
                onPin = tap@{ id ->
                    if (nearby.select(id)) return@tap
                    val cluster = densityPins.firstOrNull { it.id == id }
                    if (cluster != null) {
                        focus = densityFocus(cluster.point, view?.zoom ?: 3.0, displayWidth, displayHeight, inset.value.toInt())
                    } else {
                        val near = clusters.firstOrNull { it.id == id }
                        if (near != null)
                            when {
                                near.groups.size == 1 -> selectGroup(near.groups.first())
                                else -> {
                                    val target = near.expansion(view?.zoom ?: 3.0, mapLimit, displayWidth,
                                        displayHeight, inset.value.toInt() + 24)
                                    if (target == null) choices = near.groups else focus = target
                                }
                            }
                    }
                },
                attributionBottom = 4,
                attributionInset = liveInset,
            )
            Box(
                Modifier.fillMaxSize()
                    .padding(top = cn.zhaodk.hiking.trailInset())
                    .padding(horizontal = 16.dp, vertical = 8.dp)
            ) {
                if (!search) {
                    MapButton(MapControl.Account, tr("账户", "Account"), onProfile)
                    Row(Modifier.align(Alignment.TopEnd), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        MapButton(MapControl.Teams, tr("队伍", "Teams")) {
                            opening = false
                            onRoom(teamPanelTarget(view))
                        }
                        Box { MapLayers(
                            layer,
                            {
                                opening = false
                                layer = it
                                selected = null
                            },
                            tile,
                            { tile = it },
                            ::reset,
                        ) {
                            pickRegion = true
                        } }
                    }
                    if (selected == null) {
                        Box(Modifier.align(Alignment.BottomEnd).padding(bottom = 4.dp)
                            .graphicsLayer {
                                translationY = -liveInset().toPx()
                            }) {
                            MapButton(MapControl.Locate, tr("定位到我", "Locate me"), ::locate)
                        }
                    }
                }
                Box(Modifier.align(Alignment.TopCenter).padding(top = 6.dp)) {
                    when {
                        search && term.isNotBlank() && stop != Stop.List && selected == null ->
                            Button({
                                bound =
                                    if (bound == null)
                                        view?.uncovered(displayHeight.toFloat(), 68f, inset.value)
                                    else null
                                stop = Stop.Preview
                            }) {
                                Text(
                                    if (bound == null) tr("搜索此区域", "Search here")
                                    else tr("清除范围", "Clear area")
                                )
                            }
                        failed && stop == Stop.Map ->
                            Surface(shape = CircleShape, shadowElevation = 2.dp) {
                                TextButton({ refresh++ }) {
                                    Text(tr("加载失败，重试", "Couldn't load. Retry"))
                                }
                            }
                        busy || locating ->
                            CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
                        region.isNotBlank() && !search ->
                            Surface(shape = CircleShape, shadowElevation = 2.dp) {
                                TextButton({ pickRegion = true }) { Text(regionName, maxLines = 1) }
                            }
                    }
                }
            }
        }
    if (pickRegion)
        RegionSelection(
            region,
            { pickRegion = false },
            { code, label ->
                pickRegion = false
                region = code
                regionName = label
                prefs.edit().putString("region", code).putString("regionName", label).apply()
                reset()
                fitRegion = code.isNotBlank()
                next = ""
                refresh++
            },
            { name, point ->
                pickRegion = false
                selected = null
                frame(listOf(point), 182, 9.5)
                context.message(tr("约在$name", "Near $name"))
            },
        )
    if (choices.isNotEmpty())
        AlertDialog(
            onDismissRequest = { choices = emptyList() },
            title = { Text(tr("选择地点或线路", "Choose a place or route")) },
            text = {
                LazyColumn(Modifier.heightIn(max = 360.dp)) {
                    items(choices) { group ->
                        TextButton({ selectGroup(group) }, Modifier.fillMaxWidth()) {
                            Text(
                                group.place?.name ?: group.routes.first().title,
                                Modifier.weight(1f),
                            )
                            Icon(Icons.Outlined.ChevronRight, null)
                        }
                    }
                }
            },
            confirmButton = { TextButton({ choices = emptyList() }) { Text(tr("取消", "Cancel")) } },
        )
    if (locateError)
        AlertDialog(
            onDismissRequest = { locateError = false },
            title = { Text(tr("暂时无法定位", "Location unavailable")) },
            text = {
                Text(
                    tr("请检查定位权限和信号。你也可以手动选择地区。", "Check your location permissions and GPS signal.")
                )
            },
            confirmButton = {
                TextButton({
                    locateError = false
                    locate()
                }) {
                    Text(tr("重试", "Retry"))
                }
            },
            dismissButton = {
                TextButton({ locateError = false }) { Text(tr("继续浏览", "Keep browsing")) }
            },
        )
    live?.let { group ->
        key(group.id, owner) {
            LivePlace(group, source, actions, tile, ::openPlace, ::openRoute, showNearby, { showNearby = it }) {
                view?.let { focus = MapFocus(it.center, it.zoom) }
                live = null
            }
        }
    }
    if (activityHistory) HistoryScreen({ activityHistory = false }, onRecord)
    if (saved) SavedRoutes(onRecord, { saved = false }, true, onRoom, onPlan, onProfile)
    place?.let { PlaceDetail(it, source, actions, { place = null }, ::openRoute) }
    route?.let { RouteDetail(it, source, actions, { route = null }) }
}

@Composable internal fun muted() = MaterialTheme.colorScheme.onSurface.copy(alpha = .62f)

@Composable
internal fun pine() = if (isSystemInDarkTheme()) Color(0xffe4eddf) else Color(0xff1e3c2d)

@Composable
internal fun RoundAction(icon: ImageVector, label: String, click: () -> Unit, size: Int = 52) {
    Surface(
        shape = CircleShape,
        color = MaterialTheme.colorScheme.surface.copy(.91f),
        border = BorderStroke(.5.dp, Color.Gray.copy(.32f)),
        shadowElevation = 2.dp,
    ) {
        IconButton(click, Modifier.size(size.dp)) {
            Icon(icon, label, Modifier.size(23.dp), tint = pine())
        }
    }
}

@Composable
internal fun ActionRow(title: String, icon: ImageVector, click: () -> Unit) {
    val dark = isSystemInDarkTheme()
    Surface(
        modifier = Modifier.fillMaxWidth(),
        shape = androidx.compose.foundation.shape.RoundedCornerShape(15.dp),
        color = if (dark) Color(0xff1e2a22) else Color(0xfffffdf6),
        border = BorderStroke(1.dp, if (dark) Color(0xff35473b) else Color(0xffe4e3d7)),
    ) {
        Row(
            Modifier.clickable(onClick = click).heightIn(min = 59.dp).padding(10.dp),
            horizontalArrangement = Arrangement.spacedBy(9.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                icon,
                null,
                Modifier.size(35.dp)
                    .background(if (dark) Color(0xff2e4537) else Color(0xffe2ebdf), CircleShape)
                    .padding(7.dp),
                tint = pine(),
            )
            Text(title, color = pine(), fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
        }
    }
}

@Composable
internal fun Segments(labels: List<String>, selected: Int, choose: (Int) -> Unit) {
    val shape = androidx.compose.foundation.shape.RoundedCornerShape(9.dp)
    Row(Modifier.fillMaxWidth().background(Color.Gray.copy(.14f), shape).padding(3.dp)) {
        labels.forEachIndexed { index, label ->
            Box(
                Modifier.weight(1f)
                    .clip(shape)
                    .background(
                        if (selected == index) MaterialTheme.colorScheme.surface
                        else Color.Transparent
                    )
                    .clickable { choose(index) }
                    .padding(vertical = 8.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    label,
                    fontSize = 14.sp,
                    fontWeight = if (selected == index) FontWeight.SemiBold else FontWeight.Normal,
                )
            }
        }
    }
}

@Composable
private fun SearchBox(
    text: String,
    change: (String) -> Unit,
    cancel: () -> Unit,
    submit: () -> Unit,
    focus: () -> Unit,
    layer: Layer,
    select: (Layer) -> Unit,
    requestInput: Boolean,
    didRequest: () -> Unit,
) {
    val input = remember { FocusRequester() }
    Row(
        Modifier.padding(start = 8.dp, end = 10.dp, bottom = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            Modifier.weight(1f)
                .clip(CircleShape)
                .background(Color.Gray.copy(.13f))
                .heightIn(min = 46.dp)
                .padding(horizontal = 13.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Icon(Icons.Outlined.Search, null, tint = muted())
            BasicTextField(
                text,
                { change(it.take(120)) },
                Modifier.weight(1f).focusRequester(input).onFocusChanged { if (it.isFocused) focus() },
                textStyle =
                    LocalTextStyle.current.copy(
                        color = MaterialTheme.colorScheme.onSurface,
                        fontSize = 17.sp,
                    ),
                singleLine = true,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
                keyboardActions = KeyboardActions(onSearch = { submit() }),
                decorationBox = { content ->
                    Box {
                        if (text.isEmpty())
                            Text(tr("搜索地点或线路", "Search places or routes"), color = muted())
                        content()
                    }
                },
            )
            if (text.isNotEmpty())
                IconButton({ change("") }, Modifier.size(28.dp)) {
                    Icon(Icons.Outlined.Cancel, tr("清空", "Clear"))
                }
        }
        TextButton(cancel) { Text(tr("取消", "Cancel")) }
    }
    if (text.isNotBlank())
        Box(Modifier.padding(horizontal = 16.dp, vertical = 6.dp)) {
            Segments(
                listOf(tr("全部", "All"), tr("地点", "Places"), tr("线路", "Routes")),
                layer.ordinal,
            ) {
                select(Layer.entries[it])
            }
        }
    // Returning from a live map must not reopen the keyboard and force the drawer to .List.
    LaunchedEffect(requestInput) {
        if (requestInput) {
            input.requestFocus()
            didRequest()
        }
    }
}

@Composable
private fun MapLayers(
    layer: Layer,
    select: (Layer) -> Unit,
    tile: Int,
    setTile: (Int) -> Unit,
    reset: () -> Unit,
    pickRegion: () -> Unit,
) {
    val context = LocalContext.current
    var open by remember { mutableStateOf(false) }
    var importing by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val picker =
        rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            if (uri != null && !importing)
                scope.launch {
                    importing = true
                    setTile(0)
                    try {
                        importRaster(context, uri)
                        setTile(2)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        context.message(
                            tr(
                                "请检查空间及 MBTiles 栅格底图文件。",
                                "Check storage and the raster MBTiles file.",
                            )
                        )
                    } finally {
                        importing = false
                    }
                }
        }
    MapButton(MapControl.Layers, tr("图层", "Layers"), { open = true })
    if (importing) CircularProgressIndicator(Modifier.size(52.dp))
    DropdownMenu(open, { open = false }) {
        val labels =
            listOf(
                tr("地点与线路", "Places and routes"),
                tr("仅地点", "Places only"),
                tr("仅线路", "Routes only"),
            )
        Layer.entries.forEach { option ->
            DropdownMenuItem(
                { Text(labels[option.ordinal]) },
                {
                    select(option)
                    open = false
                },
                leadingIcon = { if (layer == option) Icon(Icons.Outlined.Check, null) },
            )
        }
        HorizontalDivider()
        MapProviderChoice(menu = true) { open = false }
        val types =
            listOf(
                tr("标准地图", "Standard map"),
                tr("卫星地图", "Satellite overview"),
                tr("离线底图", "Offline map"),
            )
        types.forEachIndexed { index, label ->
            if (index != 2 || context.rasterMap().exists())
                DropdownMenuItem(
                    { Text(label) },
                    {
                        setTile(index)
                        open = false
                    },
                    leadingIcon = { if (index == tile) Icon(Icons.Outlined.Check, null) },
                )
        }
        DropdownMenuItem(
            { Text(tr("导入 MBTiles", "Import MBTiles")) },
            {
                open = false
                picker.launch(arrayOf("*/*"))
            },
            enabled = !importing,
            leadingIcon = { Icon(Icons.Outlined.FileOpen, null) },
        )
        HorizontalDivider()
        DropdownMenuItem(
            { Text(tr("选择地区", "Choose region")) },
            {
                pickRegion()
                open = false
            },
            leadingIcon = { Icon(Icons.Outlined.Public, null) },
        )
        DropdownMenuItem(
            { Text(tr("显示全部标记", "Show all markers")) },
            {
                reset()
                open = false
            },
            leadingIcon = { Icon(Icons.Outlined.CenterFocusStrong, null) },
        )
    }
}

@Composable
internal fun ChoiceMenu(values: List<String>, index: Int, choose: (Int) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        TextButton({ open = true }) {
            Text(values[index], maxLines = 1, fontSize = 14.sp)
            Icon(Icons.Outlined.KeyboardArrowDown, null, Modifier.size(17.dp))
        }
        DropdownMenu(open, { open = false }) {
            values.forEachIndexed { i, value ->
                DropdownMenuItem(
                    { Text(value) },
                    {
                        choose(i)
                        open = false
                    },
                    leadingIcon = { if (i == index) Icon(Icons.Outlined.Check, null) },
                )
            }
        }
    }
}

@Composable
private fun ResultHeader(
    groups: List<Group>,
    data: Discovery,
    order: Int,
    choose: (Int) -> Unit,
    distance: Distance,
    select: ((Distance) -> Unit)?,
) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        val places = groups.count { it.place != null }
        val routes = groups.sumOf { it.routes.size }
        val label =
            if (data.clusters.isNotEmpty()) {
                val n = data.clusters.sumOf { it.count }
                tr("$n 个地点与线路", "$n places and routes")
            } else
                listOfNotNull(
                        if (places > 0) tr("$places 个地点", "$places places") else null,
                        if (routes > 0 || places == 0) tr("$routes 条线路", "$routes routes") else null,
                    )
                    .joinToString(" · ")
        Text(label, Modifier.weight(1f), fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
        ChoiceMenu(
            listOf(
                tr("默认排序", "Recommended"),
                tr("距离从短到长", "Shortest first"),
                tr("距离从长到短", "Longest first"),
            ),
            order,
            choose,
        )
    }
    if (select != null && data.clusters.isEmpty())
        ChoiceMenu(Distance.entries.map { tr(it.label, it.name) }, distance.ordinal) {
            select(Distance.entries[it])
        }
}

@Composable
private fun <T> stableWhileMoving(moving: State<Boolean>, latest: T): T {
    val last = remember(moving) { mutableStateOf(latest) }
    val current by rememberUpdatedState(latest)
    val presented by remember(moving) {
        derivedStateOf { if (moving.value) last.value else current }
    }
    SideEffect { if (!moving.value) last.value = latest }
    return presented
}

private data class ResultsSnapshot(
    val visible: List<Group>,
    val data: Discovery,
    val matches: Boolean,
    val busy: Boolean,
    val failed: Boolean,
    val cached: Boolean,
    val loadingMore: Boolean,
    val placesBusy: Boolean,
    val placesFailed: Boolean,
    val morePlaces: Boolean,
)

@Composable
private fun HomePlans(actions: TrailActions, refresh: Int, region: String, moving: State<Boolean>) {
    val owner = Api.userId
    val personal by
        produceState(emptyList<JSONObject>(), owner, refresh) {
            if (owner != null)
                value =
                    runCatching { Api.get("hiking/me/plans/?view=home").rows() }
                        .getOrDefault(emptyList())
        }
    val public by
        produceState(emptyList<JSONObject>(), owner, refresh, region) {
            value =
                runCatching {
                        Api.get(
                                "hiking/plans/?limit=3&seats_available=true&region=${Uri.encode(region)}"
                            )
                            .rows()
                    }
                    .getOrDefault(emptyList())
        }
    @Composable
    fun Group(title: String, items: List<JSONObject>) {
        if (items.isEmpty()) return
        Text(title, fontSize = 22.sp, fontWeight = FontWeight.Bold)
        LazyRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            items(items) { plan ->
                Column(
                    Modifier.width(250.dp)
                        .clip(androidx.compose.foundation.shape.RoundedCornerShape(20.dp))
                        .background(Color(0xff1b3a2b))
                        .clickable { actions.plan?.invoke(plan.text("id")) }
                        .padding(18.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    Text(plan.text("destination_name"), color = Color(0xfff4e5cd), fontSize = 13.sp)
                    Text(
                        plan.text("title"),
                        color = Color.White,
                        fontWeight = FontWeight.Bold,
                        maxLines = 2,
                    )
                    val time =
                        runCatching {
                                java.time.OffsetDateTime.parse(plan.text("starts_at"))
                                    .atZoneSameInstant(java.time.ZoneId.systemDefault())
                                    .format(
                                        java.time.format.DateTimeFormatter.ofPattern(
                                            "yyyy-MM-dd HH:mm"
                                        )
                                    )
                            }
                            .getOrElse { plan.text("starts_at").replace('T', ' ').take(16) }
                    Text(time, color = Color.White)
                }
            }
        }
    }
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Group(tr("我的行程", "My plans"), stableWhileMoving(moving, personal))
        Group(tr("同行招募", "Open hikes"), stableWhileMoving(moving, public))
    }
}

/** Destination chat and discovery use the same map as an in-place home visit. */
@Composable
private fun DestinationMapPage(
    destinationId: String,
    store: RouteStore,
    actions: TrailActions,
    chrome: (Boolean) -> Unit,
    exit: () -> Unit,
) {
    var retry by remember { mutableIntStateOf(0) }
    var failed by remember { mutableStateOf(false) }
    var group by remember(destinationId) { mutableStateOf<Group?>(null) }
    var detail by remember { mutableStateOf<Place?>(null) }
    var route by remember { mutableStateOf<Route?>(null) }
    var nearby by rememberSaveable { mutableStateOf(true) }
    LaunchedEffect(Unit) { chrome(false) }
    DisposableEffect(Unit) { onDispose { chrome(true) } }
    LaunchedEffect(destinationId, retry) {
        failed = false
        try {
            val id = java.util.UUID.fromString(destinationId).toString()
            val place = Api.get("hiking/spatial-catalog/?destinations=$id").rows().single { it.text("id") == id }
            group = Group(Place(place), emptyList())
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        }
    }
    val current = group
    if (current == null) {
        BackHandler(onBack = exit)
        Box(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().padding(14.dp, 6.dp)) {
            RoundAction(Icons.Outlined.Close, tr("退出现场", "Close"), exit, 46)
            if (failed) TextButton({ retry++ }, Modifier.align(Alignment.Center)) {
                Text(tr("加载失败，重试", "Couldn't load. Retry"))
            } else CircularProgressIndicator(Modifier.align(Alignment.Center))
        }
    } else {
        LivePlace(current, store, actions, 0, { detail = it }, { route = it }, nearby, { nearby = it }, exit)
        detail?.let { PlaceDetail(it, store, actions, { detail = null }, { route = it }) }
        route?.let { RouteDetail(it, store, actions, { route = null }) }
    }
}
