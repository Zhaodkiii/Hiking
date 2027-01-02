package cn.zhaodk.hiking.social

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.core.content.edit
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import androidx.exifinterface.media.ExifInterface
import cn.zhaodk.hiking.core.Api
import coil.compose.AsyncImage
import coil.request.CachePolicy
import coil.request.ImageRequest
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.time.*
import java.util.Base64
import kotlinx.coroutines.*
import org.json.JSONArray
import org.json.JSONObject

internal fun messagePayload(
    id: String,
    text: String,
    destination: Boolean,
    reply: String?,
    uploads: List<JSONObject>,
): JSONObject {
    val kind =
        when {
            uploads.size > 1 -> "album"
            uploads.isEmpty() -> "text"
            text.isBlank() -> "image"
            else -> "image_text"
        }
    return obj(
            "client_message_id" to id,
            "kind" to kind,
            "body" to text.trim().ifBlank { null },
            "reply_to_id" to reply,
        )
        .apply {
            if (destination) {
                put("presence_snapshot", obj("identity" to "unknown"))
                put("location", obj("state" to "omitted"))
            }
            if (uploads.isNotEmpty()) {
                put("media_ids", JSONArray(uploads.map { it.getString("media_id") }))
                put("upload_generations", JSONArray(uploads.map { it.getInt("generation") }))
                if (uploads.size > 1) put("presentation", "grid")
            }
        }
}

internal suspend fun prepareChatImage(
    context: Context,
    source: Uri,
    high: Boolean = false,
): Pair<JSONObject, ByteArray> =
    withContext(Dispatchers.IO) {
        // Re-encode before signing to remove EXIF/GPS. Inspect dimensions first to bound memory.
        val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        context.contentResolver.openInputStream(source)?.use {
            BitmapFactory.decodeStream(it, null, opts)
        }
        require(opts.outWidth > 0 && opts.outHeight > 0) { "请选择有效图片" }
        opts.inJustDecodeBounds = false
        opts.inSampleSize = 1
        while (
            maxOf(opts.outWidth, opts.outHeight) / opts.inSampleSize > (if (high) 3200 else 2560)
        ) opts.inSampleSize *= 2
        val orientation =
            runCatching {
                    context.contentResolver.openInputStream(source)?.use {
                        ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION, 1)
                    }
                }
                .getOrNull() ?: 1
        val raw =
            requireNotNull(
                context.contentResolver.openInputStream(source)?.use {
                    BitmapFactory.decodeStream(it, null, opts)
                }
            )
        val transform =
            Matrix().apply {
                when (orientation) {
                    ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> setScale(-1f, 1f)
                    ExifInterface.ORIENTATION_FLIP_VERTICAL -> setScale(1f, -1f)
                    ExifInterface.ORIENTATION_ROTATE_90 -> setRotate(90f)
                    ExifInterface.ORIENTATION_ROTATE_180 -> setRotate(180f)
                    ExifInterface.ORIENTATION_ROTATE_270 -> setRotate(-90f)
                    ExifInterface.ORIENTATION_TRANSPOSE -> {
                        setRotate(90f)
                        postScale(-1f, 1f)
                    }
                    ExifInterface.ORIENTATION_TRANSVERSE -> {
                        setRotate(-90f)
                        postScale(-1f, 1f)
                    }
                }
            }
        val bitmap =
            if (transform.isIdentity) raw
            else Bitmap.createBitmap(raw, 0, 0, raw.width, raw.height, transform, true)
        if (bitmap !== raw) raw.recycle()
        val out = ByteArrayOutputStream()
        val width = bitmap.width
        val height = bitmap.height
        try {
            check(bitmap.compress(Bitmap.CompressFormat.JPEG, if (high) 95 else 87, out))
        } finally {
            bitmap.recycle()
        }
        val bytes = out.toByteArray()
        require(bytes.size <= 8 * 1024 * 1024) { "图片过大，请重新选择" }
        val id = uuid()
        obj(
            "client_media_id" to id,
            "bytes" to bytes.size,
            "mime" to "image/jpeg",
            "width" to width,
            "height" to height,
            "source" to (if (isChatCamera(source, context.packageName)) "camera" else "album"),
            "quality" to (if (high) "high" else "standard"),
            "sha256" to
                MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") {
                    "%02x".format(it)
                },
            "content_md5" to
                Base64.getEncoder().encodeToString(MessageDigest.getInstance("MD5").digest(bytes)),
        ) to bytes
    }

@Composable
internal fun Conversation(nav: Navigation, id: String) {
    val user = Api.userId ?: return
    val context = LocalContext.current
    val prefs = context.getSharedPreferences("chat-drafts-" + Api.baseUrl.hashCode(), 0)
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val recent = remember(user, id) { RecentChats(context, user, id) }
    var offline by remember(user, id) { mutableStateOf(false) }
    val draftKey = "$user/$id"
    val base = CHAT + "rooms/$id/"
    var room by remember { mutableStateOf<JSONObject?>(null) }
    var messages by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var cursor by remember { mutableStateOf("") }
    var watermark by remember { mutableStateOf("0") }
    var reply by remember { mutableStateOf<JSONObject?>(null) }
    var text by remember { mutableStateOf(prefs.getString(draftKey, "").orEmpty()) }
    var images by remember { mutableStateOf<List<Uri>>(emptyList()) }
    var menu by remember { mutableStateOf(false) }
    var choosePin by remember { mutableStateOf(false) }
    var report by remember { mutableStateOf("") }
    var schedule by remember { mutableStateOf(false) }
    var scheduleAt by remember {
        mutableStateOf(LocalDateTime.now().plusHours(1).withSecond(0).withNano(0))
    }
    var searching by remember { mutableStateOf(false) }
    var query by remember { mutableStateOf("") }
    var filter by remember { mutableStateOf("") }
    var receipt by remember { mutableStateOf("") }
    val load = task()
    val send = task()
    val mutex = remember { kotlinx.coroutines.sync.Mutex() }
    val list = rememberLazyListState()
    val caps = room?.options("capabilities").orEmpty()
    var high by remember { mutableStateOf(false) }
    var review by remember { mutableIntStateOf(-1) }
    val limit = (room?.optJSONObject("limits")?.optInt("photos_per_send", 1) ?: 1).coerceIn(1, 9)
    fun changeDraft(value: String) {
        text = value
        prefs.edit { putString(draftKey, value) }
    }
    fun removeImage(uri: Uri) {
        images = images - uri
        if (isChatCamera(uri, context.packageName))
            java.io.File(context.cacheDir, "exports/chat/${uri.lastPathSegment}").delete()
        if (images.isEmpty()) {
            review = -1
            high = false
        }
    }
    fun selectPhotos(additions: List<Uri>) {
        if (additions.isEmpty() || Api.userId != user) return
        val combined = (images + additions).distinct()
        images = combined.take(limit)
        review = images.lastIndex
        if (combined.size > limit) receipt = "每次最多选择 $limit 张照片"
    }
    val picker =
        rememberLauncherForActivityResult(
            ActivityResultContracts.GetMultipleContents(),
            ::selectPhotos,
        )
    val camera = rememberChatCamera(user, id, { selectPhotos(listOf(it)) }, { receipt = it })
    val latestImages by rememberUpdatedState(images)
    DisposableEffect(user, id) {
        onDispose {
            latestImages
                .filter { isChatCamera(it, context.packageName) }
                .forEach {
                    java.io.File(context.cacheDir, "exports/chat/${it.lastPathSegment}").delete()
                }
        }
    }
    val outbox = remember(id, user) { ChatOutbox(context, user, id) }
    var queued by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var firstUnread by remember { mutableStateOf<String?>(null) }
    var pending by remember {
        mutableStateOf(prefs.getString("pending/$draftKey", null)?.let { JSONObject(it) })
    }
    suspend fun refresh(more: Boolean = false, bootstrap: Boolean = false) {
        mutex.lock()
        try {
            if (bootstrap || room == null) room = Api.get(base)
            val revision = room?.optInt("visibility_revision")
            val page =
                if (filter.isBlank())
                    Api.get(
                        base +
                            "messages/?limit=30" +
                            if (more) "&cursor=" + Uri.encode(cursor) else ""
                    )
                else
                    Api.post(
                        base + "message-search/",
                        obj("q" to filter, "cursor" to cursor.takeIf { more && it.isNotEmpty() }),
                    )
            if (revision != page.optInt("visibility_revision")) {
                messages = emptyList()
                recent.clear()
                room = Api.get(base)
                if (room?.optInt("visibility_revision") != page.optInt("visibility_revision"))
                    return
            }
            offline = false
            val fresh = page.rows()
            if (more) messages = (fresh + messages).distinctBy { it.str("id") }
            else {
                messages = fresh
                if (filter.isEmpty()) {
                    if (firstUnread == null) firstUnread = page.str("first_unread_id")
                    recent.write(fresh)
                    watermark = page.str("watermark").ifBlank { "0" }
                    val last = fresh.lastOrNull()?.str("publish_seq").orEmpty()
                    if (
                        lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED) &&
                            !choosePin && !schedule && report.isBlank() && review < 0 &&
                            last.isNotEmpty() &&
                            list.firstVisibleItemIndex == 0 &&
                            page.optInt("unread_count") > 0
                    )
                        Api.patch(base + "me/", obj("read_through" to last))
                }
            }
            cursor = page.str("next_cursor")
        } catch (e: cn.zhaodk.hiking.core.ApiError) {
            if (e.status in listOf(401, 403, 404)) {
                room = null
                messages = emptyList()
                recent.clear()
                offline = false
            }
            throw e
        } catch (e: java.io.IOException) {
            if (!more && messages.isEmpty() && filter.isBlank()) {
                recent
                    .read()
                    ?.takeIf { it.isNotEmpty() }
                    ?.let { cached ->
                        messages = cached
                        offline = true
                        cursor = ""
                    }
            }
            throw e
        } finally {
            mutex.unlock()
        }
    }
    fun submit() =
        send.launch {
            val legacy = pending
            if (legacy != null) {
                val result =
                    Api.post(base + "messages/", legacy, legacy.getString("client_message_id"))
                receipt = if (result.str("state") == "pending") "图片审核中" else ""
                pending = null
            } else {
                outbox.enqueue(requireNotNull(room), text, reply?.str("id"), images, high)
                receipt = ""
            }
            text = ""
            images.forEach { removeImage(it) }
            reply = null
            prefs.edit {
                remove(draftKey)
                remove("pending/$draftKey")
            }
            if (legacy != null) refresh(bootstrap = true)
            list.scrollToItem(0)
        }
    LaunchedEffect(outbox) {
        outbox.resume()
        outbox.watch().collect { rows ->
            val settled = queued.any { old -> rows.none { it.str("client") == old.str("client") } }
            queued = rows
            if (settled && filter.isBlank() && lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED))
                load.run { refresh(bootstrap = true) }
        }
    }
    load.resync(filter.isBlank()) { refresh(bootstrap = true) }
    // A recording or live map can cover this page without removing its composition.
    // Reload the room before reconnecting, and never acknowledge hidden messages.
    LaunchedEffect(lifecycle, filter) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            load.run { refresh(bootstrap = true) }
        }
    }
    val revision = room?.optInt("visibility_revision")
    LaunchedEffect(revision, filter, lifecycle) {
        if (revision != null && filter.isBlank()) lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            observe(id, revision, { watermark }) { event ->
                when (event.str("type")) {
                    "access.revoked" -> {
                        room = null
                        messages = emptyList()
                        recent.clear()
                        offline = false
                        load.problem = "已失去会话访问权限"
                    }
                    "ready",
                    "subscribed" ->
                        if (
                            event.str("watermark").isNotBlank() &&
                                event.str("watermark") != watermark
                        )
                            load.run { refresh() }
                    else ->
                        if (!load.busy) {
                            delay(100)
                            load.run { refresh(bootstrap = event.str("type") == "resync_required") }
                        }
                }
            }
        }
    }
    val dark = isSystemInDarkTheme()
    if (choosePin)
        room?.let { active ->
            TeamPinForm(active, { choosePin = false }) {
                choosePin = false
                load.launch { refresh() }
            }
        }
    if (report != "")
        ReportMessage(report, { report = "" }) {
            report = ""
            receipt = "举报已提交"
        }
    if (schedule)
        AlertDialog(
            onDismissRequest = { schedule = false },
            title = { Text("定时发送") },
            text = {
                Column {
                    Text(text, maxLines = 4, overflow = TextOverflow.Ellipsis)
                    DateRow("发送时间", scheduleAt) { scheduleAt = it }
                    Text(
                        "按本机时区 ${ZoneId.systemDefault().id}，可设定未来一分钟到三十天内的时间。",
                        color = secondary,
                        fontSize = 13.sp,
                    )
                    send.Status()
                }
            },
            confirmButton = {
                TextButton(
                    {
                        send.launch {
                            val time = scheduleAt.atZone(ZoneId.systemDefault()).toInstant()
                            require(Duration.between(Instant.now(), time).seconds in 60..2592000) {
                                "请选择有效的发送时间"
                            }
                            Api.post(
                                base + "scheduled/",
                                obj(
                                    "send_at" to time.toString(),
                                    "time_zone" to ZoneId.systemDefault().id,
                                    "body" to text.trim(),
                                ),
                            )
                            prefs.edit { remove(draftKey) }
                            text = ""
                            schedule = false
                            receipt = "已设置定时发送"
                        }
                    },
                    enabled = !send.busy,
                ) {
                    Text("确认")
                }
            },
            dismissButton = { TextButton({ schedule = false }) { Text("取消") } },
        )
    if (review >= 0 && images.isNotEmpty()) {
        PhotoReview(
            images,
            review,
            text,
            high,
            ::changeDraft,
            { high = it },
            ::removeImage,
            { review = -1 },
            {
                review = -1
                submit()
            },
        )
    }
    val enter = remember(id) { androidx.compose.animation.core.Animatable(0f) }
    LaunchedEffect(id) { enter.animateTo(1f, androidx.compose.animation.core.tween(230)) }
    Column(
        Modifier.imePadding().graphicsLayer {
            translationX = size.width * .2f * (1f - enter.value)
            alpha = .4f + .6f * enter.value
        }
    ) {
        val teamId = room?.optJSONObject("team")?.str("plan_id")
        val destination = room?.str("destination_id")
        ChatHeader(room, nav::back, { person -> nav.go(Page("person", person, id)) },
            details = when {
                !teamId.isNullOrBlank() -> { { nav.go(Page("live", teamId)) } }
                !destination.isNullOrBlank() -> { { nav.placeMap(destination, id) } }
                else -> null
            }) {
            if (room?.str("type") == "destination" && room?.str("state") == "open")
                IconButton({ nav.placeMap(room?.str("destination_id").orEmpty(), id) }) {
                    Icon(Icons.Outlined.Map, "现场地图", tint = pine)
                }
            if (room?.optJSONObject("team") != null && room?.str("state") == "open")
                IconButton({ nav.go(Page("positions", id)) }) {
                    Icon(Icons.Outlined.Map, "队友位置", tint = pine)
                }
            Box {
                IconButton({ menu = true }) { Icon(Icons.Outlined.MoreHoriz, "更多", tint = pine) }
                DropdownMenu(menu, { menu = false }) {
                    room?.optJSONObject("peer")?.optJSONObject("author")?.let { person ->
                        DropdownMenuItem(
                            { Text("查看个人主页") },
                            {
                                menu = false
                                nav.go(Page("person", person.str("id"), id))
                            },
                        )
                    }
                    DropdownMenuItem(
                        { Text("搜索聊天记录") },
                        {
                            menu = false
                            searching = true
                        },
                    )
                    DropdownMenuItem(
                        { Text("收藏") },
                        {
                            menu = false
                            nav.open("saved")
                        },
                    )
                    if (room?.optJSONObject("limits")?.optBoolean("can_schedule") == true)
                        DropdownMenuItem(
                            { Text("定时发送") },
                            {
                                menu = false
                                schedule = true
                            },
                            enabled =
                                text.isNotBlank() &&
                                    images.isEmpty() &&
                                    reply == null &&
                                    pending == null &&
                                    !send.busy,
                        )
                    DropdownMenuItem(
                        { Text("定时消息") },
                        {
                            menu = false
                            nav.open("scheduled")
                        },
                    )
                    if ("team_pin" in caps)
                        DropdownMenuItem(
                            { Text("在地图选点") },
                            {
                                menu = false
                                choosePin = true
                            },
                        )
                    if (room?.optJSONObject("team") != null)
                        DropdownMenuItem(
                            { Text("队伍卡片") },
                            {
                                menu = false
                                nav.go(
                                    Page("cards", room!!.getJSONObject("team").getString("plan_id"))
                                )
                            },
                        )
                    if (room?.optJSONObject("team") != null)
                        DropdownMenuItem(
                            { Text("我的队伍") },
                            {
                                menu = false
                                nav.go(
                                    Page("live", room!!.getJSONObject("team").getString("plan_id"))
                                )
                            },
                        )
                    if (room?.str("type") == "destination")
                        DropdownMenuItem(
                            { Text("关注地点聊天室") },
                            {
                                menu = false
                                send.launch {
                                    Api.patch(base + "me/", obj("followed" to true))
                                    receipt = "已关注"
                                }
                            },
                        )
                    DropdownMenuItem(
                        { Text("消息通知") },
                        {
                            menu = false
                            nav.go(Page("room-policy", id, room?.str("type").orEmpty()))
                        },
                    )
                    DropdownMenuItem(
                        { Text("隐私与举报") },
                        {
                            menu = false
                            nav.open("privacy")
                        },
                    )
                }
            }
        }
        if (searching)
            Row(verticalAlignment = Alignment.CenterVertically) {
                OutlinedTextField(
                    query,
                    { query = it },
                    Modifier.weight(1f),
                    singleLine = true,
                    placeholder = { Text("输入关键词") },
                )
                TextButton({ filter = query.trim() }) { Text("搜索") }
                TextButton({
                    searching = false
                    query = ""
                    filter = ""
                }) {
                    Text("取消")
                }
            }
        if (offline)
            Text(
                "离线查看 · 最近的文字消息，内容可能已更新",
                Modifier.padding(horizontal = 16.dp),
                color = secondary,
                fontSize = 13.sp,
            )
        if (load.problem != null) load.Status { load.launch { refresh(bootstrap = true) } }
        room?.optJSONObject("peer")?.let { peer ->
            if (peer.optInt("remaining") > 0 && "send" in caps)
                Text(
                    "对方回复前还可发送 ${peer.optInt("remaining")} 条消息",
                    Modifier.padding(horizontal = 16.dp, vertical = 5.dp),
                    fontSize = 13.sp,
                    color = secondary,
                )
        }
        if (room?.optJSONObject("peer")?.str("chat_mode") == "reply_available")
            Text(
                "回复后，双方可继续聊天",
                Modifier.fillMaxWidth().padding(8.dp),
                textAlign = TextAlign.Center,
                color = secondary,
                fontSize = 13.sp,
            )
        room?.rows("pinned_cards")?.firstOrNull()?.let { card ->
            val pid = room?.optJSONObject("team")?.str("plan_id").orEmpty()
            Row(
                Modifier.fillMaxWidth()
                    .clickable(enabled = validId(pid)) { nav.go(Page("cards", pid)) }
                    .padding(horizontal = 16.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(Icons.Outlined.PushPin, "置顶", tint = pine)
                Text(
                    card.str("summary"),
                    Modifier.weight(1f),
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                Icon(Icons.Outlined.ChevronRight, "查看", tint = secondary)
            }
        }
        Box(Modifier.weight(1f).fillMaxWidth().background(if (dark) Color.Black else Color.White)) {
            if (messages.isEmpty() && queued.isEmpty()) {
                if (load.busy) Loading()
                else
                    Text(
                        if (filter.isBlank()) "暂无消息" else "没有找到相关消息",
                        Modifier.align(Alignment.Center),
                        color = secondary,
                    )
            }
            LazyColumn(
                state = list,
                reverseLayout = true,
                contentPadding = PaddingValues(12.dp),
                verticalArrangement = Arrangement.spacedBy(0.dp, Alignment.Top),
            ) {
                if (filter.isBlank())
                    items(
                        queued.filterNot { row ->
                            messages.any { it.str("client_message_id") == row.str("client") }
                        },
                        key = { "queued." + it.str("client") },
                    ) { row ->
                        OutgoingRow(
                            row,
                            { send.launch { outbox.retry(row.getString("client")) } },
                            { send.launch { outbox.cancel(row.getString("client")) } },
                        )
                    }
                val timeline = messages
                itemsIndexed(timeline.asReversed(), key = { _, item -> item.getString("id") }) {
                    index,
                    message ->
                    val previous = timeline.getOrNull(timeline.lastIndex - index - 1)
                    val grouped = groupMessage(previous, message, firstUnread.orEmpty())
                    sectionTime(previous, message)?.let { label ->
                        Text(
                            label,
                            Modifier.fillMaxWidth().padding(vertical = 7.dp),
                            fontSize = 12.sp,
                            textAlign = TextAlign.Center,
                            color = secondary,
                        )
                    }
                    if (firstUnread == message.str("id") && filter.isBlank()) UnreadLine()
                    Spacer(Modifier.height(if (grouped) 4.dp else 12.dp))
                    Bubble(
                        message,
                        room,
                        offline,
                        grouped,
                        profile = { nav.go(Page("person", it, id)) },
                        reply = { reply = message },
                        action = { action ->
                            send.launch {
                                val mid = message.getString("id")
                                val address = base + "messages/$mid/"
                                when (action) {
                                    "saved" -> {
                                        Api.post(
                                            CHAT + "me/saved/",
                                            obj(
                                                "room_id" to id,
                                                "message_ids" to JSONArray(listOf(mid)),
                                            ),
                                        )
                                        receipt = "已收藏"
                                    }
                                    "hide" ->
                                        Api.post(
                                            base + "hidden/",
                                            obj("message_ids" to JSONArray(listOf(mid))),
                                        )
                                    "remove" -> Api.delete(address)
                                    "direct" -> {
                                        val author = message.getJSONObject("author").getString("id")
                                        val card = Api.get(base + "authors/$author/card/")
                                        val direct =
                                            Api.post(
                                                CHAT + "direct/",
                                                obj(
                                                    "contact_token" to
                                                        card.getString("contact_token")
                                                ),
                                            )
                                        nav.room(direct.getString("room_id"))
                                    }
                                    "block" ->
                                        Api.post(
                                            CHAT + "me/blocks/",
                                            obj(
                                                "room_id" to id,
                                                "public_author_id" to
                                                    message.getJSONObject("author").getString("id"),
                                            ),
                                        )
                                    "report" -> {
                                        report = address + "reports/"
                                        return@launch
                                    }
                                    else -> {
                                        val reaction = address + "reactions/$action/"
                                        if (
                                            message.rows("reactions").any {
                                                it.str("key") == action && it.optBoolean("mine")
                                            }
                                        )
                                            Api.delete(reaction)
                                        else Api.put(reaction)
                                    }
                                }
                                refresh()
                            }
                        },
                    )
                }
                if (cursor.isNotBlank())
                    item { TextButton({ load.launch { refresh(more = true) } }) { Text("加载更早消息") } }
            }
        }
        if (send.busy || send.problem != null) send.Status()
        if (receipt.isNotBlank())
            Text(receipt, Modifier.padding(horizontal = 16.dp), color = secondary)
        if (pending != null && !send.busy)
            Row {
                TextButton({ submit() }) { Text("重新发送") }
                TextButton({
                    pending = null
                    prefs.edit { remove("pending/$draftKey") }
                }) {
                    Text("取消发送")
                }
            }
        if (reply != null)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "回复：" + reply!!.str("body"),
                    Modifier.weight(1f).padding(start = 14.dp),
                    maxLines = 1,
                )
                IconButton({ reply = null }) { Icon(Icons.Outlined.Close, "取消回复") }
            }
        if (images.isNotEmpty())
            LazyRow {
                itemsIndexed(images, key = { _, image -> image.toString() }) { index, uri ->
                    Box {
                        AsyncImage(
                            uri,
                            null,
                            Modifier.padding(5.dp)
                                .size(66.dp)
                                .clip(RoundedCornerShape(10.dp))
                                .clickable(enabled = !send.busy) { review = index },
                            contentScale = ContentScale.Crop,
                        )
                        IconButton(
                            { removeImage(uri) },
                            Modifier.align(Alignment.TopEnd).size(29.dp),
                            enabled = !send.busy,
                        ) {
                            Icon(Icons.Outlined.Cancel, "移除")
                        }
                    }
                }
            }
        if (!offline && "send" in caps && !searching)
            Composer(
                room,
                text,
                images.isNotEmpty(),
                !send.busy && pending == null,
                ::changeDraft,
                { if (images.size < limit) picker.launch("image/*") else review = 0 },
                { if (images.size < limit) camera() else review = 0 },
                { load.launch { refresh() } },
                { choosePin = true },
                { if (reply == null) schedule = true else receipt = "回复消息无法定时发送" },
                { submit() },
            )
        else if (room != null && !searching)
            Text(
                when {
                    "muted" in caps -> "当前已被禁言"
                    room?.optJSONObject("peer")?.str("chat_mode") == "waiting" -> "等待对方回复后可继续聊天"
                    room?.optBoolean("team_ended") == true -> "队伍已结束，仅可查看历史消息"
                    else -> "当前会话只读"
                },
                Modifier.fillMaxWidth().padding(16.dp),
                textAlign = TextAlign.Center,
                color = secondary,
            )
    }
}

private val emojis =
    mapOf("like" to "👍", "heart" to "❤️", "thanks" to "🙏", "laugh" to "😄", "check" to "✅")

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun Bubble(
    message: JSONObject,
    room: JSONObject?,
    offline: Boolean,
    grouped: Boolean,
    profile: (String) -> Unit,
    reply: () -> Unit,
    action: (String) -> Unit,
) {
    val mine = message.optBoolean("mine")
    val dark = isSystemInDarkTheme()
    val author = message.optJSONObject("author")
    val authorName = author?.str("name").orEmpty().ifBlank { if (mine) "我" else "徒友" }
    val clipboard = LocalClipboardManager.current
    val text = message.str("body")
    val ink = if (mine) Color.White else if (dark) Color(0xffe7f3ec) else Color(0xff152e25)
    val tint = if (dark) Color(0xffabc0b1) else Color(0xff647669)
    val paper =
        when {
            mine && dark -> Color(0xff0a84ff)
            mine -> Color(0xff007aff)
            dark -> Color(0xff1c1c1e)
            else -> Color(0xfff2f2f7)
        }
    val caps = room?.options("capabilities").orEmpty()
    var menu by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf("") }
    Row(
        Modifier.fillMaxWidth(),
        horizontalArrangement =
            Arrangement.spacedBy(9.dp, if (mine) Alignment.End else Alignment.Start),
    ) {
        if (!mine && grouped) Spacer(Modifier.width(36.dp))
        if (!mine && !grouped)
            Box(
                Modifier.clickable(enabled = !offline && author != null) {
                    author?.let { profile(it.str("id")) }
                }
            ) {
                Portrait(
                    authorName,
                    author?.str("avatar_url").orEmpty(),
                    size = 36,
                    look = author?.optJSONObject("avatar_look"),
                )
            }
        Column(
            Modifier.fillMaxWidth(.79f),
            horizontalAlignment = if (mine) Alignment.End else Alignment.Start,
            verticalArrangement = Arrangement.spacedBy(5.dp),
        ) {
            val identity =
                when (message.str("identity")) {
                    "onsite" -> " · 在现场"
                    "offsite" -> " · 不在现场"
                    else -> ""
                }
            if (!mine && !grouped && room?.str("type") != "direct")
                Text(authorName + identity, color = tint, fontSize = 13.sp)
            val onlyImage = text.isEmpty() && message.rows("attachments").isNotEmpty()
            val shape = RoundedCornerShape(19.dp)
            Column(
                Modifier.clip(shape)
                    .background(if (onlyImage) Color.Transparent else paper)
                    .combinedClickable(
                        enabled = !offline,
                        onClick = { menu = true },
                        onLongClick = { menu = true },
                    )
                    .padding(
                        horizontal = if (onlyImage) 0.dp else 14.dp,
                        vertical = if (onlyImage) 0.dp else 10.dp,
                    ),
                verticalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                message.optJSONObject("reply_to")?.let {
                    Text(
                        it.str("excerpt").ifBlank { "引用内容不可用" },
                        fontSize = 13.sp,
                        color = tint,
                        maxLines = 2,
                    )
                }
                val media = message.rows("attachments")
                val draw: @Composable (JSONObject) -> Unit = { item ->
                    if (item.str("visibility") == "folded")
                        RevealMedia(
                            message,
                            item,
                            room?.optInt("visibility_revision") ?: -1,
                            media.size > 1,
                        )
                    else ChatImage(item, media.size > 1)
                }
                if (media.size == 1) draw(media.first())
                else
                    media.chunked(if (media.size == 4) 2 else 3).forEach { group ->
                        Row(horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                            group.forEach { draw(it) }
                        }
                    }
                message.optJSONObject("pin")?.let { pin ->
                    var show by remember { mutableStateOf(false) }
                    Text("📍 " + pin.str("label"), Modifier.clickable { show = true }, color = ink)
                    val point = pin.optJSONObject("point")
                    if (show && point != null)
                        Dialog({ show = false }) {
                            Surface(shape = RoundedCornerShape(18.dp)) {
                                Column {
                                    Bar(pin.str("label"), { show = false })
                                    val marker =
                                        cn.zhaodk.hiking.explore.MapPin(
                                            "pin",
                                            point.getDouble("lat") to point.getDouble("lon"),
                                            pin.str("label"),
                                        )
                                    cn.zhaodk.hiking.explore.TrailMap(
                                        Modifier.fillMaxWidth().height(380.dp),
                                        pins = listOf(marker),
                                    )
                                }
                            }
                        }
                }
                message.optJSONObject("location")?.let {
                    Text(it.str("label"), fontSize = 12.sp, color = tint)
                }
                message.optJSONObject("resource")?.let {
                    Text(
                        it.str("title").ifBlank { it.str("name").ifBlank { "分享已失效" } },
                        color = ink,
                    )
                }
                message.optJSONObject("card")?.let {
                    Text(it.str("summary"), fontWeight = FontWeight.Bold, color = ink)
                }
                if (text.isNotBlank()) Text(text, fontSize = 17.sp, lineHeight = 23.sp, color = ink)
                if (
                    text.isBlank() &&
                        media.isEmpty() &&
                        listOf("card", "resource", "pin").none { message.has(it) }
                )
                    Text("[消息不可用]", color = tint)
                DropdownMenu(menu, { menu = false }) {
                    if ("react" in caps)
                        Row {
                            emojis.forEach { (key, glyph) ->
                                Text(
                                    glyph,
                                    Modifier.clickable {
                                            menu = false
                                            action(key)
                                        }
                                        .padding(9.dp),
                                    fontSize = 20.sp,
                                )
                            }
                        }
                    val choices = buildList {
                        if ("send" in caps) add("reply" to "回复")
                        if (text.isNotBlank()) add("copy" to "复制")
                        add("saved" to "收藏")
                        if (!mine && room?.str("type") != "direct" && author != null)
                            add("direct" to "私聊")
                        if (mine) add("remove" to "撤回")
                        add("hide" to "仅对我隐藏")
                        if (!mine && author != null) {
                            add("report" to "举报")
                            add("block" to "屏蔽")
                        }
                    }
                    choices.forEach { (key, label) ->
                        DropdownMenuItem(
                            { Text(label) },
                            {
                                menu = false
                                when (key) {
                                    "copy" -> clipboard.setText(AnnotatedString(text))
                                    "reply" -> reply()
                                    "remove",
                                    "hide",
                                    "block" -> confirm = key
                                    else -> action(key)
                                }
                            },
                        )
                    }
                }
            }
            if (message.rows("reactions").isNotEmpty())
                Row {
                    message.rows("reactions").forEach { reaction ->
                        val glyph = emojis[reaction.str("key")].orEmpty()
                        Text(
                            "$glyph ${reaction.optInt("count")}",
                            Modifier.clickable(enabled = "react" in caps) {
                                    action(reaction.str("key"))
                                }
                                .padding(3.dp),
                            fontSize = 12.sp,
                        )
                    }
                }
        }
    }
    if (confirm.isNotBlank())
        Confirm(
            when (confirm) {
                "remove" -> "撤回这条消息？"
                "hide" -> "仅对我隐藏这条消息？"
                "block" -> "屏蔽该用户？"
                else -> "举报这条消息？"
            },
            authorName + " · " + text.take(40),
            { confirm = "" },
        ) {
            action(confirm)
            confirm = ""
        }
}

@Composable
private fun ChatImage(media: JSONObject, small: Boolean) {
    val id = media.str("media_id")
    val context = LocalContext.current
    var open by remember { mutableStateOf(false) }
    var url by remember(id, open) { mutableStateOf("") }
    var error by remember(id, open) { mutableStateOf(false) }
    var retry by remember { mutableIntStateOf(0) }
    LaunchedEffect(id, open, retry) {
        if (id.isNotBlank())
            try {
                val link =
                    Api.post(
                        CHAT + "media/$id/access/",
                        obj("variant" to if (open) "display" else "thumb"),
                    )
                url =
                    link.str("url").takeIf {
                        link.optBoolean("available") && it.startsWith("https://")
                    } ?: error("不可用")
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = true
            }
    }
    val model =
        remember(url) {
            ImageRequest.Builder(context)
                .data(url)
                .diskCachePolicy(CachePolicy.DISABLED)
                .memoryCachePolicy(CachePolicy.DISABLED)
                .build()
        }
    val aspect =
        (media.optDouble("width", 1.0) / media.optDouble("height", 1.0))
            .toFloat()
            .coerceIn(.6f, 1.9f)
    Box(
        (if (small) Modifier.size(72.dp) else Modifier.width(194.dp).aspectRatio(aspect))
            .clip(RoundedCornerShape(8.dp))
            .background(secondary.copy(alpha = .12f))
            .clickable(id.isNotBlank()) {
                if (error) {
                    error = false
                    retry++
                } else open = true
            },
        contentAlignment = Alignment.Center,
    ) {
        when {
            id.isBlank() -> Text("图片已折叠")
            error -> Text("重试")
            url.isBlank() -> CircularProgressIndicator(Modifier.size(24.dp))
            else ->
                AsyncImage(
                    model,
                    "聊天图片",
                    Modifier.fillMaxSize(),
                    contentScale = ContentScale.Crop,
                    onError = { error = true },
                )
        }
    }
    if (open)
        Dialog(
            { open = false },
            properties =
                androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false),
        ) {
            Box(
                Modifier.fillMaxSize().background(Color.Black),
                contentAlignment = Alignment.Center,
            ) {
                if (error) Text("图片不可用", color = Color.White)
                else if (url.isNotBlank())
                    ZoomPhoto(model, { open = false }, failure = { error = true })
                else CircularProgressIndicator()
                IconButton(
                    { open = false },
                    Modifier.align(Alignment.TopStart).systemBarsPadding(),
                ) {
                    Icon(Icons.Outlined.Close, "关闭", tint = Color.White)
                }
            }
        }
}
