package cn.zhaodk.hiking.social

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.unit.sp
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.tr
import coil.compose.AsyncImage
import java.time.*
import kotlinx.coroutines.*
import org.json.JSONObject

internal fun contactPayload(card: JSONObject): JSONObject {
    val id = card.str("contact_id")
    if (validId(id)) return obj("contact_id" to id)
    val token = card.str("contact_token")
    require(token.isNotEmpty()) { "联系人信息已过期" }
    return obj("contact_token" to token)
}

@Composable
internal fun Person(nav: Navigation, p: Page) {
    val load = task()
    val action = task()
    var card by remember { mutableStateOf<JSONObject?>(null) }
    var confirm by remember { mutableStateOf("") }
    var menu by remember { mutableStateOf(false) }
    val room = p.title
    val path =
        CHAT +
            if (room.isNotEmpty()) "rooms/$room/authors/${p.id}/card/"
            else "contacts/${p.id}/profile/"
    suspend fun fetch(): JSONObject {
        val result = Api.get(path)
        if (room.isNotBlank()) check(result.optJSONObject("author")?.str("id") == p.id) { "联系人已变更" }
        card = result
        return result
    }
    fun perform(kind: String) =
        action.launch {
            val current = fetch()
            require(kind in current.options("actions")) { "联系人状态已变更" }
            when (kind) {
                "direct" -> {
                    val result = Api.post(CHAT + "direct/", contactPayload(current))
                    val id = result.getString("room_id")
                    if (room == id) nav.back() else nav.room(id)
                }
                "block" -> {
                    check(validId(room))
                    Api.post(
                        CHAT + "me/blocks/",
                        obj("room_id" to room, "public_author_id" to p.id),
                    )
                    nav.back()
                }
                "deny" -> {
                    Api.post(CHAT + "me/denies/", contactPayload(current))
                    nav.back()
                }
            }
        }
    LaunchedEffect(p) { load.run { fetch() } }
    val actions = card?.options("actions").orEmpty()
    val public = card?.str("public_id").orEmpty()
    val commands: @Composable () -> Unit = {
        if ("deny" in actions || "block" in actions)
            Box {
                IconButton({ menu = true }, enabled = !action.busy) {
                    Icon(Icons.Outlined.MoreHoriz, "更多", tint = pine)
                }
                DropdownMenu(menu, { menu = false }) {
                    if ("block" in actions)
                        DropdownMenuItem(
                            { Text("屏蔽此人的消息") },
                            {
                                menu = false
                                confirm = "block"
                            },
                        )
                    if ("deny" in actions)
                        DropdownMenuItem(
                            { Text("拉黑此人") },
                            {
                                menu = false
                                confirm = "deny"
                            },
                        )
                }
            }
    }
    Column {
        load.Status { load.launch { fetch() } }
        action.Status()
        if (validId(public)) PublicProfile(nav, public, { perform("direct") }, commands)
        else {
            Bar(tr("个人主页", "Profile"), nav::back) { commands() }
            if (card != null)
                Empty(tr("主页暂不可见", "Profile unavailable"), icon = Icons.Outlined.Lock) {
                    if ("direct" in actions)
                        Primary(tr("私聊", "Chat"), !action.busy) { perform("direct") }
                }
        }
    }
    if (confirm.isNotEmpty())
        Confirm(if (confirm == "deny") "拉黑此人？" else "屏蔽此人的消息？", "可在联系人隐私设置中解除。", { confirm = "" }) {
            perform(confirm)
            confirm = ""
        }
}

@Composable
internal fun ReportMessage(path: String, dismiss: () -> Unit, sent: () -> Unit) {
    val load = task()
    var category by remember { mutableStateOf("spam") }
    var detail by remember { mutableStateOf("") }
    val request = remember(category, detail) { uuid() }
    AlertDialog(
        { if (!load.busy) dismiss() },
        title = { Text(tr("举报消息", "Report message")) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                listOf(
                        "spam" to "广告或垃圾消息",
                        "abuse" to "辱骂或骚扰",
                        "privacy" to "侵犯隐私",
                        "other" to "其他",
                    )
                    .forEach { (key, label) ->
                        Row(
                            Modifier.fillMaxWidth().clickable(!load.busy) { category = key },
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            RadioButton(category == key, { category = key }, enabled = !load.busy)
                            Text(label)
                        }
                    }
                OutlinedTextField(
                    detail,
                    { if (it.length <= 1000) detail = it },
                    label = { Text("补充说明（选填）") },
                    minLines = 3,
                    maxLines = 8,
                    enabled = !load.busy,
                )
                Text("提交后可在隐私与举报中查看处理进展。", fontSize = 13.sp, color = secondary)
                load.Status()
            }
        },
        confirmButton = {
            TextButton(
                {
                    load.launch {
                        Api.post(
                            path,
                            obj(
                                "client_request_id" to request,
                                "category" to category,
                                "detail" to detail.trim().ifBlank { null },
                            ),
                            request,
                        )
                        sent()
                    }
                },
                enabled = !load.busy,
            ) {
                Text("提交举报")
            }
        },
        dismissButton = { TextButton(dismiss, enabled = !load.busy) { Text("取消") } },
    )
}

@Composable
internal fun RevealMedia(
    message: JSONObject,
    attachment: JSONObject,
    revision: Int,
    small: Boolean,
) {
    var open by remember { mutableStateOf(false) }
    val context = androidx.compose.ui.platform.LocalContext.current
    TextButton({ open = true }) {
        Icon(Icons.Outlined.VisibilityOff, null)
        if (!small) Text(tr("查看陌生人图片", "View image from stranger"))
    }
    if (!open) return
    androidx.lifecycle.compose.LifecycleEventEffect(androidx.lifecycle.Lifecycle.Event.ON_PAUSE) {
        open = false
    }
    val mid = message.getString("id")
    val rid = message.getString("room_id")
    var url by remember(mid, revision) { mutableStateOf("") }
    val load = task()
    LaunchedEffect(mid, revision) {
        load.run {
            val page =
                Api.get(CHAT + "rooms/$rid/messages/$mid/context/?reveal=true&before=0&after=0")
            check(page.str("anchor_id") == mid && page.optInt("visibility_revision") == revision) {
                "访问权限已更新"
            }
            val row = page.rows().single { it.str("id") == mid && it.str("room_id") == rid }
            val media =
                row.rows("attachments").single {
                    it.str("visibility") == "visible" &&
                        it.getInt("ordinal") == attachment.getInt("ordinal")
                }
            val link =
                Api.post(
                    CHAT + "media/" + media.getString("media_id") + "/access/",
                    obj("variant" to "display", "reveal" to true),
                )
            check(link.optBoolean("available") && link.str("url").startsWith("https://")) {
                "图片不可用"
            }
            url = link.getString("url")
            val expires = instant(link.str("expires_at")) ?: Instant.now().plusSeconds(60)
            delay(Duration.between(Instant.now(), expires).toMillis().coerceIn(0L, 60_000L))
            open = false
        }
    }
    androidx.compose.ui.window.Dialog(
        { open = false },
        properties =
            androidx.compose.ui.window.DialogProperties(
                usePlatformDefaultWidth = false,
                securePolicy = androidx.compose.ui.window.SecureFlagPolicy.SecureOn,
            ),
    ) {
        Box(
            Modifier.fillMaxSize().background(Color.Black).clickable { open = false },
            contentAlignment = Alignment.Center,
        ) {
            if (url.isNotBlank()) {
                val request =
                    remember(url) {
                        coil.request.ImageRequest.Builder(context)
                            .data(url)
                            .diskCachePolicy(coil.request.CachePolicy.DISABLED)
                            .memoryCachePolicy(coil.request.CachePolicy.DISABLED)
                            .build()
                    }
                AsyncImage(
                    request,
                    "查看图片",
                    Modifier.fillMaxSize(),
                    contentScale = ContentScale.Fit,
                    onError = { load.problem = "图片不可用" },
                )
            } else if (load.busy) CircularProgressIndicator()
            if (load.problem != null) Text("图片不可用", color = Color.White)
            IconButton({ open = false }, Modifier.align(Alignment.TopStart).statusBarsPadding()) {
                Icon(Icons.Outlined.Close, "关闭", tint = Color.White)
            }
        }
    }
}
