package cn.zhaodk.hiking.social

import android.Manifest.permission.CAMERA
import android.content.pm.PackageManager
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.*
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import cn.zhaodk.hiking.core.Api
import coil.compose.AsyncImage
import coil.request.CachePolicy
import coil.request.ImageRequest
import java.io.File
import java.time.*
import kotlinx.coroutines.*
import org.json.JSONObject

internal fun isChatCamera(uri: Uri, packageName: String): Boolean =
    uri.scheme == "content" &&
        uri.authority == "$packageName.files" &&
        uri.pathSegments.take(2) == listOf("exports", "chat") &&
        uri.pathSegments.size == 3 &&
        uri.lastPathSegment?.removeSuffix(".jpg")?.let(::validId) == true

@Composable
internal fun rememberChatCamera(
    owner: String,
    room: String,
    receive: (Uri) -> Unit,
    error: (String) -> Unit,
): () -> Unit {
    val context = LocalContext.current
    val folder = remember { File(context.cacheDir, "exports/chat") }
    var pending by rememberSaveable(owner, room) { mutableStateOf<String?>(null) }
    val result =
        rememberLauncherForActivityResult(ActivityResultContracts.TakePicture()) { ok ->
            val target = pending?.let(Uri::parse)
            pending = null
            if (target != null && isChatCamera(target, context.packageName)) {
                val file = File(folder, target.lastPathSegment!!)
                if (ok && file.length() > 0 && owner == Api.userId) receive(target)
                else file.delete()
            }
        }
    LaunchedEffect(folder) {
        withContext(Dispatchers.IO) {
            folder
                .listFiles()
                ?.filter { it.isFile && System.currentTimeMillis() - it.lastModified() > 86400000L }
                ?.forEach { it.delete() }
        }
    }
    fun launch() {
        if (owner != Api.userId) return
        val file = File(folder, uuid() + ".jpg")
        try {
            folder.mkdirs()
            val uri = FileProvider.getUriForFile(context, context.packageName + ".files", file)
            pending = uri.toString()
            result.launch(uri)
        } catch (_: Exception) {
            file.delete()
            pending = null
            error("无法打开相机，请尝试从相册选择")
        }
    }
    val permission =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
            if (it) launch() else error("未获得相机权限，可从相册选择照片")
        }
    return {
        if (ContextCompat.checkSelfPermission(context, CAMERA) == PackageManager.PERMISSION_GRANTED)
            launch()
        else permission.launch(CAMERA)
    }
}

@Composable
internal fun ZoomPhoto(
    model: Any,
    close: () -> Unit,
    zoomed: (Boolean) -> Unit = {},
    failure: () -> Unit = {},
) {
    var scale by remember(model) { mutableFloatStateOf(1f) }
    var translation by remember(model) { mutableStateOf(Offset.Zero) }
    Box(
        Modifier.fillMaxSize()
            .clip(RoundedCornerShape(0.dp))
            .pointerInput(model) {
                detectTapGestures(
                    onTap = { close() },
                    onDoubleTap = {
                        scale = if (scale == 1f) 2.5f else 1f
                        translation = Offset.Zero
                        zoomed(scale > 1f)
                    },
                )
            }
            .pointerInput(model) {
                awaitEachPhotoGesture(
                    zoom = { scale },
                    offset = { translation },
                    set = { z, t ->
                        scale = z
                        translation = t
                        zoomed(z > 1f)
                    },
                )
            }
    ) {
        AsyncImage(
            model,
            "照片",
            Modifier.fillMaxSize().graphicsLayer {
                scaleX = scale
                scaleY = scale
                translationX = translation.x
                translationY = translation.y
            },
            contentScale = ContentScale.Fit,
            onError = { failure() },
        )
    }
}

private suspend fun androidx.compose.ui.input.pointer.PointerInputScope.awaitEachPhotoGesture(
    zoom: () -> Float,
    offset: () -> Offset,
    set: (Float, Offset) -> Unit,
) {
    awaitEachGesture {
        awaitFirstDown(requireUnconsumed = false)
        do {
            val e = awaitPointerEvent()
            if (e.changes.size > 1 || zoom() > 1f) {
                val next = (zoom() * e.calculateZoom()).coerceIn(1f, 5f)
                val dx = size.width * (next - 1f) * .5f
                val dy = size.height * (next - 1f) * .5f
                val t = offset() + e.calculatePan()
                set(next, Offset(t.x.coerceIn(-dx, dx), t.y.coerceIn(-dy, dy)))
                e.changes.forEach { it.consume() }
            }
        } while (e.changes.any { it.pressed })
    }
}

@Composable
internal fun PhotoReview(
    photos: List<Uri>,
    index: Int,
    caption: String,
    high: Boolean,
    change: (String) -> Unit,
    quality: (Boolean) -> Unit,
    remove: (Uri) -> Unit,
    close: () -> Unit,
    submit: () -> Unit,
) {
    val pager = rememberPagerState(index.coerceIn(0, photos.lastIndex)) { photos.size }
    val context = LocalContext.current
    var zoom by remember { mutableStateOf(false) }
    LaunchedEffect(pager.currentPage) { zoom = false }
    Dialog(close, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(Modifier.fillMaxSize().background(Color.Black).imePadding().systemBarsPadding()) {
            Row(
                Modifier.fillMaxWidth().padding(8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                IconButton(close) { Icon(Icons.Outlined.Close, "关闭", tint = Color.White) }
                Text("${pager.currentPage+1} / ${photos.size}", color = Color.White)
                IconButton({
                    photos.getOrNull(pager.currentPage)?.let(remove)
                    zoom = false
                }) {
                    Icon(Icons.Outlined.Delete, "移除", tint = Color.White)
                }
            }
            HorizontalPager(
                pager,
                Modifier.weight(1f),
                userScrollEnabled = !zoom,
                key = { photos[it].toString() },
            ) { i ->
                val uri = photos[i]
                val model =
                    remember(uri) {
                        ImageRequest.Builder(context)
                            .data(uri)
                            .memoryCachePolicy(CachePolicy.DISABLED)
                            .diskCachePolicy(CachePolicy.DISABLED)
                            .build()
                    }
                ZoomPhoto(model, close, { zoom = it })
            }
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Checkbox(high, quality)
                Text("高清", color = Color.White, modifier = Modifier.clickable { quality(!high) })
            }
            Row(
                Modifier.fillMaxWidth().padding(start = 14.dp, end = 14.dp, bottom = 12.dp),
                verticalAlignment = Alignment.Bottom,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                TextField(
                    caption,
                    change,
                    Modifier.weight(1f),
                    maxLines = 5,
                    placeholder = { Text("添加配文…") },
                    shape = RoundedCornerShape(20.dp),
                    colors =
                        TextFieldDefaults.colors(
                            focusedIndicatorColor = Color.Transparent,
                            unfocusedIndicatorColor = Color.Transparent,
                        ),
                )
                Button(submit, colors = ButtonDefaults.buttonColors(containerColor = pine)) {
                    Text("发送")
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun AttachmentPanel(
    room: JSONObject,
    sent: () -> Unit,
    photos: Boolean,
    pin: Boolean,
    schedule: Boolean,
    canSchedule: Boolean,
    close: () -> Unit,
    album: () -> Unit,
    camera: () -> Unit,
    location: () -> Unit,
    timing: () -> Unit,
) {
    val actions = room.options("actions")
    val tabs = buildList {
        if (photos) add("相册" to Icons.Outlined.PhotoLibrary)
        if (pin) add("位置" to Icons.Outlined.Place)
        if ("resource" in actions) {
            add("地点" to Icons.Outlined.Place)
            add("路线" to Icons.Outlined.Route)
            add("行程" to Icons.Outlined.CalendarMonth)
        }
        if ("forward" in actions) add("收藏" to Icons.Outlined.StarOutline)
    }
    var active by remember { mutableStateOf(tabs.firstOrNull()?.first.orEmpty()) }
    val sheet = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    val gray = secondary.copy(alpha = .13f)
    ModalBottomSheet(
        onDismissRequest = close,
        sheetState = sheet,
        containerColor = MaterialTheme.colorScheme.surface,
        dragHandle = null,
    ) {
        Column(Modifier.fillMaxWidth().fillMaxHeight(.665f).imePadding()) {
            Box(
                Modifier.padding(top = 5.dp)
                    .size(36.dp, 5.dp)
                    .align(Alignment.CenterHorizontally)
                    .background(gray, CircleShape)
            )
            Box(
                Modifier.fillMaxWidth().height(56.dp).padding(horizontal = 16.dp),
                contentAlignment = Alignment.Center,
            ) {
                IconButton(
                    close,
                    Modifier.align(Alignment.CenterStart)
                        .size(44.dp)
                        .border(.7.dp, gray, CircleShape),
                ) {
                    Icon(Icons.Outlined.Close, "关闭")
                }
                Text(
                    if (active == "相册") "最近" else active,
                    fontWeight = FontWeight.Bold,
                    fontSize = 17.sp,
                )
                if (schedule && canSchedule)
                    IconButton(
                        {
                            close()
                            timing()
                        },
                        Modifier.align(Alignment.CenterEnd),
                    ) {
                        Icon(Icons.Outlined.Schedule, "定时发送")
                    }
            }
            Box(Modifier.weight(1f).fillMaxWidth()) {
                when (active) {
                    "相册" ->
                        Row(Modifier.fillMaxWidth().fillMaxHeight(.63f)) {
                            Box(
                                Modifier.weight(1f).fillMaxHeight().background(gray).clickable {
                                    close()
                                    camera()
                                },
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    Icons.Outlined.PhotoCamera,
                                    "拍照",
                                    Modifier.size(38.dp),
                                    tint = secondary,
                                )
                            }
                            Column(
                                Modifier.weight(2f).fillMaxHeight(),
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement =
                                    Arrangement.spacedBy(42.dp, Alignment.CenterVertically),
                            ) {
                                Text("访问照片，选择要发送的图片", fontSize = 15.sp, color = secondary)
                                OutlinedButton({
                                    close()
                                    album()
                                }) {
                                    Text("选择照片")
                                }
                            }
                        }
                    "位置" ->
                        Link("在地图选点", Icons.Outlined.Place) {
                            close()
                            location()
                        }
                    else ->
                        key(active) {
                            ResourcePanel(active, room) {
                                close()
                                sent()
                            }
                        }
                }
            }
            Row(
                Modifier.fillMaxWidth()
                    .padding(16.dp)
                    .border(.7.dp, gray, CircleShape)
                    .padding(6.dp)
            ) {
                tabs.forEach { (title, icon) ->
                    val tint = if (active == title) iosBlue else LocalContentColor.current
                    val bg by
                        androidx.compose.animation.animateColorAsState(
                            if (active == title) iosBlue.copy(alpha = .15f) else Color.Transparent,
                            label = "附件选择",
                        )
                    Column(
                        Modifier.weight(1f)
                            .clip(CircleShape)
                            .background(bg)
                            .clickable { active = title }
                            .padding(vertical = 5.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Icon(icon, null, Modifier.size(29.dp), tint = tint)
                        Text(title, color = tint, fontSize = 11.sp, lineHeight = 14.sp)
                    }
                }
            }
        }
    }
}

internal fun resourceCommand(tab: String, row: JSONObject, client: String): JSONObject {
    val id = row.str("id")
    if (tab == "收藏") {
        require(
            row.optBoolean("available") &&
                validId(row.str("room_id")) &&
                validId(row.str("message_id"))
        )
        return obj(
            "source_room_id" to row.getString("room_id"),
            "message_ids" to org.json.JSONArray().put(row.getString("message_id")),
        )
    }
    require(validId(id))
    val item =
        when (tab) {
            "地点" -> obj("type" to "destination", "destination_id" to id)
            "路线" -> {
                require(
                    !row.optBoolean("demo") &&
                        row.str("coverage") == "complete" &&
                        validId(row.str("version_id"))
                )
                obj(
                    "type" to "route",
                    "route_id" to id,
                    "version_id" to row.getString("version_id"),
                )
            }
            "行程" -> {
                require(
                    row.str("visibility") == "public" &&
                        row.str("lifecycle") in setOf("scheduled", "confirmed") &&
                        row.optBoolean("route_available", true) &&
                        instant(row.str("starts_at"))?.isAfter(Instant.now()) == true &&
                        (row.str("lifecycle") == "confirmed" ||
                            instant(row.str("meet_at"))?.isAfter(Instant.now()) != false)
                )
                obj("type" to "plan", "plan_id" to id)
            }
            else -> error("无法发送此内容")
        }
    return obj("client_message_id" to client, "kind" to "resource", "resource" to item)
}

@Composable
private fun ResourcePanel(tab: String, room: JSONObject, done: () -> Unit) {
    var search by remember { mutableStateOf("") }
    var rows by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var cursor by remember { mutableStateOf("") }
    var target by remember { mutableStateOf<JSONObject?>(null) }
    val load = task()
    val send = task()
    val path =
        when (tab) {
            "地点" -> "hiking/destinations/"
            "路线" -> "hiking/routes/"
            "行程" -> "hiking/plans/"
            else -> CHAT + "me/saved/"
        }
    fun label(row: JSONObject) =
        row.str("name")
            .ifBlank { row.str("title") }
            .ifBlank { row.optJSONObject("message")?.str("body").orEmpty() }
            .ifBlank { "图片或附件" }
    suspend fun fetch(more: Boolean) {
        val page = Api.get(path + if (more) "?cursor=" + Uri.encode(cursor) else "")
        cursor = page.str("next_cursor").ifBlank { page.str("next") }
        rows =
            (if (more) rows else emptyList()) +
                page.rows().filter { runCatching { resourceCommand(tab, it, "") }.isSuccess }
    }
    LaunchedEffect(tab) { load.run { fetch(false) } }
    Column(Modifier.fillMaxSize().padding(horizontal = 16.dp)) {
        OutlinedTextField(
            search,
            { search = it },
            Modifier.fillMaxWidth(),
            placeholder = { Text("搜索$tab") },
            singleLine = true,
            shape = CircleShape,
            leadingIcon = { Icon(Icons.Outlined.Search, null) },
        )
        load.Status { load.launch { fetch(false) } }
        send.Status()
        val filtered = rows.filter { label(it).contains(search.trim(), true) }
        LazyColumn {
            items(filtered) { row -> Link(label(row)) { target = row } }
            if (filtered.isEmpty() && !load.busy)
                item { Text("暂无可分享内容", Modifier.padding(vertical = 24.dp), color = secondary) }
            if (cursor.isNotEmpty())
                item {
                    TextButton({ load.launch { fetch(true) } }, enabled = !load.busy) {
                        Text("加载更多")
                    }
                }
        }
    }
    target?.let { row ->
        val client = remember(row) { uuid() }
        Confirm("分享到 ${room.str("title")}？", label(row), { target = null }) {
            target = null
            send.launch {
                val base = CHAT + "rooms/${room.getString("room_id")}/"
                val live = Api.get(base)
                check(canDeliver(deliveryScope(room), live, 0)) { "会话状态已变化" }
                val forward = tab == "收藏"
                check((if (forward) "forward" else "resource") in live.options("actions")) {
                    "会话权限已变化"
                }
                Api.post(
                    base + if (forward) "forwards/" else "messages/",
                    resourceCommand(tab, row, client),
                    client,
                )
                done()
            }
        }
    }
}
