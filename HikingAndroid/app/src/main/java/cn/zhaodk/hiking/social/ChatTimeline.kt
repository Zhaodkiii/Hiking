package cn.zhaodk.hiking.social

import android.content.Intent
import android.speech.RecognizerIntent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.zhaodk.hiking.core.tr
import java.time.*
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.*
import org.json.JSONObject

internal val iosBlue: Color
    @Composable get() = if (isSystemInDarkTheme()) Color(0xff0a84ff) else Color(0xff007aff)

internal fun groupMessage(
    previous: JSONObject?,
    message: JSONObject,
    unread: String,
    zone: ZoneId = ZoneId.systemDefault(),
): Boolean {
    if (previous == null || message.str("id") == unread) return false
    if (message.optBoolean("mine") != previous.optBoolean("mine")) return false
    val author = message.optJSONObject("author")?.str("id")
    if (
        !message.optBoolean("mine") &&
            (author.isNullOrBlank() || author != previous.optJSONObject("author")?.str("id"))
    )
        return false
    if (listOf(message, previous).any { it.str("kind") in setOf("system", "withdrawn", "revoked") })
        return false
    if (
        message.str("identity").ifBlank { "unknown" } !=
            previous.str("identity").ifBlank { "unknown" }
    )
        return false
    val before = instant(previous.str("published_at"))?.atZone(zone) ?: return false
    val now = instant(message.str("published_at"))?.atZone(zone) ?: return false
    return now.toLocalDate() == before.toLocalDate() &&
        Duration.between(before, now).abs() <= Duration.ofSeconds(120)
}

internal fun sectionTime(
    previous: JSONObject?,
    message: JSONObject,
    now: ZonedDateTime = ZonedDateTime.now(),
): String? {
    val next = instant(message.str("published_at"))?.atZone(now.zone) ?: return null
    val last = previous?.let { instant(it.str("published_at"))?.atZone(now.zone) }
    if (
        last != null &&
            last.toLocalDate() == next.toLocalDate() &&
            Duration.between(last, next).seconds < 300
    )
        return null
    val prefix =
        when (next.toLocalDate()) {
            now.toLocalDate() -> tr("今天", "Today")
            now.toLocalDate().minusDays(1) -> tr("昨天", "Yesterday")
            else ->
                next.format(
                    DateTimeFormatter.ofPattern(if (next.year == now.year) "M/d" else "yyyy/M/d")
                )
        }
    return prefix + " " + next.format(DateTimeFormatter.ofPattern("HH:mm"))
}

@Composable
internal fun ChatHeader(
    room: JSONObject?,
    back: () -> Unit,
    person: (String) -> Unit,
    details: (() -> Unit)? = null,
    actions: @Composable RowScope.() -> Unit,
) {
    val team = room?.optJSONObject("team")
    val peer = room?.optJSONObject("peer")
    val author = peer?.optJSONObject("author")
    val title = room?.str("title") ?: tr("聊天", "Chat")
    val subtitle =
        when {
            room?.optBoolean("team_ended") == true -> tr("队伍已结束 · 只读", "Team ended · Read only")
            team != null ->
                tr("队伍群聊 · ${team.rows("members").size} 人", "Team · ${team.rows("members").size}")
            peer != null && peer.optBoolean("is_mutual") -> tr("互相关注", "Mutuals")
            peer != null && peer.optBoolean("has_dialogue") -> tr("私聊", "Direct")
            peer != null -> tr("陌生人", "Stranger")
            room != null -> tr("地点群聊", "Place chat")
            else -> ""
        }
    Box(
        Modifier.fillMaxWidth()
            .background(if (isSystemInDarkTheme()) Color(0xff1c1c1e) else Color(0xfff2f2f7))
            .height(64.dp)
            .padding(horizontal = 16.dp),
        contentAlignment = Alignment.Center,
    ) {
        val border = Modifier.border(.7.dp, secondary.copy(alpha = .17f), CircleShape)
        IconButton(back, Modifier.align(Alignment.CenterStart).then(border).size(44.dp)) {
            Icon(Icons.Outlined.ChevronLeft, tr("返回", "Back"))
        }
        Row(
            Modifier.widthIn(max = 174.dp).heightIn(min = 44.dp)
                .clickable(enabled = author != null || details != null) {
                    if (author != null) person(author.str("id")) else details?.invoke()
                },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (author != null)
                Portrait(
                    author.str("name"),
                    author.str("avatar_url"),
                    size = 32,
                    look = author.optJSONObject("avatar_look"),
                )
            Column(
                horizontalAlignment =
                    if (author == null) Alignment.CenterHorizontally else Alignment.Start
            ) {
                Text(
                    title,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (subtitle != "")
                    Text(subtitle, color = secondary, fontSize = 12.sp, maxLines = 1)
            }
        }
        Row(Modifier.align(Alignment.CenterEnd).then(border).height(44.dp), content = actions)
    }
}

@Composable
internal fun UnreadLine() {
    Row(
        Modifier.fillMaxWidth().padding(vertical = 10.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        HorizontalDivider(Modifier.weight(1f), color = iosBlue)
        Text(tr("以下是新消息", "New messages"), fontSize = 12.sp, color = iosBlue)
        HorizontalDivider(Modifier.weight(1f), color = iosBlue)
    }
}

@Composable
internal fun OutgoingRow(data: JSONObject, retry: () -> Unit, cancel: () -> Unit) {
    val phase = data.str("phase")
    val count = data.rows("parts").size
    val body = data.str("text")
    Column(Modifier.fillMaxWidth().padding(vertical = 4.dp), horizontalAlignment = Alignment.End) {
        Column(Modifier.fillMaxWidth(.76f), horizontalAlignment = Alignment.End) {
            Text(
                listOfNotNull(
                        if (count > 0) tr("[$count 张图片]", "[$count photos]") else null,
                        body.ifBlank { null },
                    )
                    .joinToString(" "),
                Modifier.background(iosBlue.copy(alpha = .66f), RoundedCornerShape(19.dp))
                    .padding(horizontal = 14.dp, vertical = 10.dp),
                color = Color.White,
                fontSize = 17.sp,
                lineHeight = 23.sp,
            )
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    when (phase) {
                        "pending" -> "图片审核中"
                        "failed",
                        "rejected" -> data.str("error").ifBlank { "发送失败" }
                        "sending" -> "发送中…"
                        "uploading" -> "正在上传 ${data.optInt("index")+1} / $count"
                        "waiting" -> "网络异常，等待重试"
                        else -> "等待发送…"
                    },
                    Modifier.weight(1f, false),
                    color = secondary,
                    fontSize = 13.sp,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                if (phase == "failed") TextButton(retry) { Text("重试") }
                TextButton(cancel) { Text(if (phase == "rejected") "移除" else "取消") }
            }
        }
    }
}

@Composable
internal fun Composer(
    room: JSONObject?,
    text: String,
    hasImages: Boolean,
    enabled: Boolean,
    change: (String) -> Unit,
    pick: () -> Unit,
    camera: () -> Unit,
    sent: () -> Unit,
    pin: () -> Unit,
    schedule: () -> Unit,
    submit: () -> Unit,
) {
    val context = androidx.compose.ui.platform.LocalContext.current
    val dictate =
        rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result
            ->
            if (result.resultCode == android.app.Activity.RESULT_OK && enabled)
                result.data
                    ?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
                    ?.firstOrNull()
                    ?.takeIf { it.isNotBlank() }
                    ?.let { change(text + it) }
        }
    val send = text.isNotBlank() || hasImages
    val caps = room?.options("capabilities").orEmpty()
    var menu by remember { mutableStateOf(false) }
    var emoji by remember { mutableStateOf(false) }
    val title = room?.str("title").orEmpty()
    val hint =
        if (room?.str("type") == "team") tr("发到$title…", "Message $title…")
        else tr("说点什么…", "Say something…")
    HorizontalDivider(color = secondary.copy(alpha = .13f))
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(7.dp),
    ) {
        val outline = secondary.copy(alpha = .22f)
        val canSchedule = room?.optJSONObject("limits")?.optBoolean("can_schedule") == true
        if ("image" in caps || "team_pin" in caps || canSchedule)
            Box {
                IconButton(
                    { menu = true },
                    Modifier.size(46.dp).border(.7.dp, outline, CircleShape),
                    enabled = enabled,
                ) {
                    Icon(Icons.Outlined.Add, "图片或位置", tint = iosBlue)
                }
                if (menu)
                    AttachmentPanel(
                        room ?: return@Box,
                        sent,
                        "image" in caps,
                        "team_pin" in caps,
                        canSchedule,
                        text.isNotBlank() && !hasImages,
                        { menu = false },
                        pick,
                        camera,
                        pin,
                        schedule,
                    )
            }
        Row(
            Modifier.weight(1f)
                .heightIn(min = 46.dp)
                .background(
                    if (isSystemInDarkTheme()) Color(0xff1c1c1e) else Color(0xfff2f2f7),
                    RoundedCornerShape(23.dp),
                )
                .border(.7.dp, outline, RoundedCornerShape(23.dp))
                .padding(start = 16.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            BasicTextField(
                text,
                change,
                Modifier.weight(1f).padding(vertical = 10.dp),
                enabled = enabled,
                maxLines = 5,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Send),
                keyboardActions = KeyboardActions(onSend = { if (send && enabled) submit() }),
                textStyle =
                    LocalTextStyle.current.copy(
                        color = LocalContentColor.current,
                        fontSize = 17.sp,
                    ),
                decorationBox = { inner ->
                    if (text.isEmpty())
                        Text(
                            hint,
                            color = secondary.copy(alpha = .7f),
                            fontSize = 17.sp,
                            maxLines = 1,
                        )
                    inner()
                },
            )
            IconButton({ emoji = !emoji }, enabled = enabled) {
                Icon(Icons.Outlined.SentimentSatisfiedAlt, "表情")
            }
            if (send)
                IconButton(submit, enabled = enabled) {
                    Icon(Icons.Outlined.ArrowCircleUp, "发送", Modifier.size(36.dp), tint = iosBlue)
                }
            else
                IconButton(
                    {
                        try {
                            dictate.launch(
                                Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                                    .putExtra(
                                        RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                                        RecognizerIntent.LANGUAGE_MODEL_FREE_FORM,
                                    )
                                    .putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
                            )
                        } catch (_: Exception) {
                            android.widget.Toast.makeText(
                                    context,
                                    "当前设备没有可用的语音输入服务",
                                    android.widget.Toast.LENGTH_SHORT,
                                )
                                .show()
                        }
                    },
                    enabled = enabled,
                ) {
                    Icon(Icons.Outlined.MicNone, "语音输入", Modifier.size(29.dp))
                }
        }
    }
    androidx.compose.animation.AnimatedVisibility(visible = emoji) {
        LazyRow(Modifier.fillMaxWidth()) {
            items(listOf("😀", "👍", "❤️", "🙏", "🌲", "🏔️", "🥾", "🎉", "💪", "😂", "😄", "✅")) {
                glyph ->
                Text(
                    glyph,
                    Modifier.clickable(enabled = enabled) { change(text + glyph) }.padding(11.dp),
                    fontSize = 25.sp,
                )
            }
        }
    }
}
