package cn.zhaodk.hiking.social

import android.Manifest.permission.POST_NOTIFICATIONS
import android.app.NotificationManager
import android.app.TimePickerDialog
import android.content.Intent
import android.os.Build
import android.provider.Settings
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import cn.zhaodk.hiking.core.AccountScope
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.tr
import java.time.*
import kotlinx.coroutines.*
import org.json.JSONObject

private const val preferencePath = "notifications/preferences/"

private fun JSONObject.tag() = "\"" + getString("revision") + "\""

@Composable
private fun Group(title: String, content: @Composable ColumnScope.() -> Unit) {
    Text(
        title,
        Modifier.padding(
            start = 20.dp,
            top = if (title == tr("本机", "This device")) 10.dp else 20.dp,
            bottom = 8.dp,
        ),
        fontSize = 16.sp,
        fontWeight = FontWeight.SemiBold,
        color = secondary,
    )
    Surface(
        shape = RoundedCornerShape(26.dp),
        color = if (isSystemInDarkTheme()) MaterialTheme.colorScheme.surface else Color.White,
    ) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp), content = content)
    }
}

@Composable
private fun NoticeLink(
    label: String,
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    value: String = "",
    chevron: Boolean = true,
    action: () -> Unit,
) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = 52.dp).clickable(onClick = action),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Icon(icon, null, Modifier.size(23.dp), tint = pine)
        Text(label, Modifier.weight(1f), fontSize = 17.sp)
        if (value.isNotEmpty()) Text(value, color = secondary.copy(alpha = .76f), fontSize = 15.sp)
        if (chevron)
            Icon(
                Icons.Outlined.ChevronRight,
                null,
                Modifier.size(19.dp),
                tint = secondary.copy(alpha = .45f),
            )
    }
}

@Composable
private fun Toggle(
    label: String,
    value: Boolean,
    enabled: Boolean = true,
    change: (Boolean) -> Unit,
) {
    Row(
        Modifier.fillMaxWidth().heightIn(min = 52.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, Modifier.weight(1f), fontSize = 17.sp)
        cn.zhaodk.hiking.TrailSwitch(value, enabled, change)
    }
}

@Composable
internal fun NoticeSettings(nav: Navigation, section: String) {
    val user = Api.userId?.takeUnless { Api.guest }
    val context = LocalContext.current
    val load = task()
    val manager = context.getSystemService(NotificationManager::class.java)
    val notifyPrefs = remember { context.getSharedPreferences("push.permission", 0) }
    var asked by remember { mutableStateOf(notifyPrefs.getBoolean("asked", false)) }
    var allowed by remember { mutableStateOf(manager?.areNotificationsEnabled() == true) }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        allowed = manager?.areNotificationsEnabled() == true
    }
    val permission =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
            asked = true
            notifyPrefs.edit().putBoolean("asked", true).apply()
            allowed = it
        }
    var snapshot by remember { mutableStateOf<JSONObject?>(null) }
    var devices by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var selected by remember { mutableStateOf<JSONObject?>(null) }
    suspend fun fetch() {
        if (user != null)
            withContext(AccountScope(user)) {
                snapshot = Api.get(preferencePath)
                if (section == "devices") devices = Api.get("notifications/devices/").rows()
            }
    }
    LaunchedEffect(user) { load.run { fetch() } }
    fun change(key: String, value: Any) {
        val current = snapshot ?: return
        if (user == null) return
        load.launch {
            withContext(AccountScope(user)) {
                snapshot =
                    Api.patch(
                        preferencePath,
                        obj("changes" to obj(key to value)),
                        ifMatch = current.tag(),
                    )
                if (section == "quiet") nav.back()
            }
        }
    }
    val values = snapshot?.optJSONObject("values")
    val on = tr("已开启", "Enabled")
    val off = tr("已关闭", "Disabled")
    val title =
        when (section) {
            "quiet" -> tr("免打扰时段", "Quiet hours")
            "topics" -> tr("分类提醒", "Categories")
            "devices" -> tr("设备与推送自检", "Devices and diagnostics")
            else -> tr("消息通知", "Notifications")
        }
    val pageBackground = if (isSystemInDarkTheme()) Color(0xff171d1c) else Color(0xfff0f5f3)
    val fieldBackground = if (isSystemInDarkTheme()) Color(0xff262d2a) else Color.White
    val faint = if (isSystemInDarkTheme()) Color(0xffabb0af) else Color(0xff848788)
    if (user == null) {
        Column(Modifier.fillMaxSize().background(pageBackground)) {
            Bar(title, nav::back)
            Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)) {
                Text(
                    tr("本机", "This device"),
                    Modifier.padding(start = 20.dp, top = 14.dp, bottom = 8.dp),
                    fontSize = 16.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = faint,
                )
                val ask = Build.VERSION.SDK_INT >= 33 && !allowed && !asked
                Row(
                    Modifier.fillMaxWidth()
                        .clip(RoundedCornerShape(28.dp))
                        .background(fieldBackground)
                        .clickable {
                            if (Build.VERSION.SDK_INT >= 33 && ask)
                                permission.launch(POST_NOTIFICATIONS)
                            else
                                load.launch {
                                    context.startActivity(
                                        Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                            .putExtra(
                                                Settings.EXTRA_APP_PACKAGE,
                                                context.packageName,
                                            )
                                    )
                                }
                        }
                        .heightIn(min = 54.dp)
                        .padding(horizontal = 20.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(Icons.Outlined.NotificationsNone, null, Modifier.size(24.dp), tint = pine)
                    Spacer(Modifier.width(13.dp))
                    Text(tr("系统通知", "System notifications"), Modifier.weight(1f), fontSize = 17.sp)
                    Text(
                        if (allowed) on else if (ask) tr("未询问", "Not requested") else off,
                        fontSize = 15.sp,
                        color = faint,
                    )
                }
                load.Status()
                Text(
                    tr("账号提醒需登录", "Sign in to configure alerts"),
                    Modifier.padding(start = 20.dp, top = 25.dp, bottom = 8.dp),
                    fontSize = 16.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = faint,
                )
                Box(
                    Modifier.fillMaxWidth()
                        .clip(RoundedCornerShape(28.dp))
                        .background(fieldBackground)
                        .clickable { nav.login() }
                        .heightIn(min = 52.dp)
                        .padding(horizontal = 20.dp),
                    contentAlignment = Alignment.CenterStart,
                ) {
                    Text(tr("登录", "Sign in"), color = pine, fontSize = 17.sp)
                }
                Text(
                    tr("未登录时不会订阅账号消息。", "Account alerts are unavailable while signed out."),
                    Modifier.padding(start = 20.dp, top = 5.dp),
                    fontSize = 13.sp,
                    color = faint,
                )
            }
        }
        return
    }
    Column(Modifier.fillMaxSize().background(pageBackground)) {
        Bar(title, nav::back)
        load.Status { load.launch { fetch() } }
        Column(
            Modifier.verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp)
                .padding(bottom = 34.dp)
        ) {
            if (section == "notice-settings" || section == "devices") {
                Group(tr("本机", "This device")) {
                    NoticeLink(
                        tr("系统通知", "System notifications"),
                        Icons.Outlined.NotificationsNone,
                        if (allowed) on
                        else if (!asked && Build.VERSION.SDK_INT >= 33) tr("未询问", "Not requested")
                        else off,
                        chevron = false,
                    ) {
                        load.launch {
                            context.startActivity(
                                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                    .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                            )
                        }
                    }
                    if (!allowed && Build.VERSION.SDK_INT >= 33) {
                        HorizontalDivider(color = faint.copy(alpha = .16f))
                        Box(
                            Modifier.fillMaxWidth().heightIn(min = 52.dp).clickable {
                                permission.launch(POST_NOTIFICATIONS)
                            },
                            contentAlignment = Alignment.CenterStart,
                        ) {
                            Text(tr("开启通知", "Enable notifications"), color = pine, fontSize = 17.sp)
                        }
                    }
                    HorizontalDivider(color = faint.copy(alpha = .16f))
                    if (section == "devices" && values != null) {
                        Toggle(
                            tr("桌面角标", "App badge"),
                            values.optBoolean("badge_enabled"),
                            !load.busy,
                        ) {
                            change("badge_enabled", it)
                        }
                    }
                    if (section == "notice-settings" && values != null) {
                        NoticeLink(
                            tr("设备与推送自检", "Devices and diagnostics"),
                            Icons.Outlined.PhoneAndroid,
                        ) {
                            nav.open("devices")
                        }
                    }
                }
                if (section == "devices") cn.zhaodk.hiking.push.DeliveryStatus()
                else
                    Text(
                        tr(
                            "系统通知关闭后，仍可在消息页查看通知。桌面角标只统计主列表未静音的消息。",
                            "With notifications off, alerts remain in Messages. Badges count unmuted chats in the main list.",
                        ),
                        Modifier.padding(horizontal = 20.dp, vertical = 8.dp),
                        fontSize = 13.sp,
                        lineHeight = 16.sp,
                        color = faint,
                    )
            }
            if (values != null)
                when (section) {
                    "quiet" ->
                        QuietHours(values.getJSONObject("quiet"), !load.busy) {
                            change("quiet", it)
                        }
                    "topics" -> {
                        val topics = values.getJSONObject("topics")
                        Group(title) {
                            listOf(
                                    "chat" to tr("私聊", "Direct chats"),
                                    "team" to tr("队伍群", "Team chats"),
                                    "requests" to tr("陌生人消息", "Message requests"),
                                    "place" to tr("已订阅地点群", "Followed places"),
                                    "trip" to tr("行程与同行", "Trips and companions"),
                                    "social" to tr("社交互动", "Social activity"),
                                    "system" to tr("服务公告", "Service notices"),
                                )
                                .forEach { (key, label) ->
                                    Toggle(label, topics.optBoolean(key), !load.busy) {
                                        change("topics", obj(key to it))
                                    }
                                }
                        }
                        Text(
                            if (values.optBoolean("push_enabled"))
                                tr(
                                    "群聊静音不影响行程变更和集合提醒。",
                                    "Muted groups still receive trip changes and meet-up alerts.",
                                )
                            else
                                tr(
                                    "账号推送已关闭，分类选择将保留，重新开启后生效。",
                                    "Preferences will apply when push notifications are enabled.",
                                ),
                            Modifier.padding(10.dp),
                            fontSize = 13.sp,
                            color = secondary,
                        )
                    }
                    "devices" -> {
                        Group(tr("已登记的设备", "Registered devices")) {
                            if (devices.isEmpty())
                                Text(tr("暂无设备", "No devices"), Modifier.padding(vertical = 16.dp))
                            devices.forEach { device ->
                                val enabled = device.optBoolean("enabled")
                                Row(
                                    Modifier.padding(vertical = 12.dp),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Column(Modifier.weight(1f)) {
                                        Text(device.str("alias"), fontWeight = FontWeight.Medium)
                                        Text(
                                            (if (enabled) on else off) +
                                                " · " +
                                                stamp(device.str("last_seen")),
                                            color = secondary,
                                            fontSize = 13.sp,
                                        )
                                    }
                                    if (enabled)
                                        TextButton({ selected = device }) {
                                            Text(
                                                tr("停用", "Disable"),
                                                color = MaterialTheme.colorScheme.error,
                                            )
                                        }
                                }
                            }
                        }
                    }
                    else -> {
                        Group(tr("账号提醒", "Account alerts")) {
                            Toggle(
                                tr("接收推送通知", "Receive push notifications"),
                                values.optBoolean("push_enabled"),
                                !load.busy,
                            ) {
                                change("push_enabled", it)
                            }
                            HorizontalDivider(color = faint.copy(alpha = .16f))
                            NoticeLink(tr("分类提醒", "Categories"), Icons.Outlined.GridView) {
                                nav.open("topics")
                            }
                            HorizontalDivider(color = faint.copy(alpha = .16f))
                            NoticeLink(
                                tr("免打扰时段", "Quiet hours"),
                                Icons.Outlined.DarkMode,
                                if (values.optJSONObject("quiet")?.optBoolean("enabled") == true) on
                                else off,
                            ) {
                                nav.open("quiet")
                            }
                            HorizontalDivider(color = faint.copy(alpha = .16f))
                            Toggle(
                                tr("允许通知声音", "Notification sounds"),
                                values.optBoolean("sound"),
                                !load.busy,
                            ) {
                                change("sound", it)
                            }
                        }
                        Text(
                            tr(
                                "声音最终由 Android 决定。单个会话可在聊天详情中单独设置。",
                                "Android controls sound. Individual conversations can be configured in chat details.",
                            ),
                            Modifier.padding(horizontal = 20.dp, vertical = 8.dp),
                            fontSize = 13.sp,
                            lineHeight = 16.sp,
                            color = faint,
                        )
                        Group(tr("应用内提醒", "In-app notifications")) {
                            listOf(
                                    "in_app_banner" to tr("横幅", "Banner"),
                                    "in_app_sound" to tr("声音", "Sound"),
                                    "in_app_haptic" to tr("触感", "Haptics"),
                                )
                                .forEach { (k, v) ->
                                    Toggle(v, values.optBoolean(k), !load.busy) { change(k, it) }
                                }
                        }
                        Group(tr("隐私", "Privacy")) {
                            Toggle(
                                tr("锁屏显示类型", "Show category on lock screen"),
                                values.str("preview") == "type",
                                !load.busy,
                            ) {
                                change("preview", if (it) "type" else "generic")
                            }
                            Toggle(
                                tr("应用内显示类型", "Show category in app"),
                                values.optBoolean("in_app_detail"),
                                !load.busy,
                            ) {
                                change("in_app_detail", it)
                            }
                        }
                        Group(tr("自选订阅", "Subscriptions")) {
                            listOf(
                                    "campaign" to tr("活动通知", "Events"),
                                    "route" to tr("路线推荐", "Route suggestions"),
                                )
                                .forEach { (k, v) ->
                                    Toggle(v, k in values.options("consent_topics"), !load.busy) {
                                        granted ->
                                        load.launch {
                                            withContext(AccountScope(user)) {
                                                Api.put(
                                                    "notifications/consents/$k/",
                                                    obj(
                                                        "granted" to granted,
                                                        "copy_rev" to "1",
                                                        "source" to "android.settings",
                                                        "expected_rev" to
                                                            values
                                                                .getJSONObject("consent_revisions")
                                                                .getString(k),
                                                    ),
                                                )
                                                fetch()
                                            }
                                        }
                                    }
                                }
                        }
                        Text(
                            tr(
                                "开启即同意接收对应推荐，按本地时间 09:00–20:00 发送。每天最多 1 条，7 天最多 2 条。可随时关闭。",
                                "Opt in to recommendations from 09:00 to 20:00 local time. At most one per day and two per week. Turn off at any time.",
                            ),
                            Modifier.padding(10.dp),
                            fontSize = 13.sp,
                            color = secondary,
                        )
                        Link(tr("查看通知中心", "Notification center"), Icons.Outlined.Inbox) {
                            nav.open("notifications")
                        }
                    }
                }
        }
    }
    selected?.let { device ->
        Confirm(
            tr("停用此设备的推送？", "Disable push notifications on this device?"),
            device.str("alias"),
            { selected = null },
        ) {
            selected = null
            load.launch {
                withContext(AccountScope(user)) {
                    Api.delete(
                        "notifications/devices/" + device.getString("device_ref") + "/",
                        ifMatch = device.tag(),
                    )
                    fetch()
                }
            }
        }
    }
}

@Composable
private fun QuietHours(source: JSONObject, enabled: Boolean, save: (JSONObject) -> Unit) {
    val context = LocalContext.current
    var active by remember(source) { mutableStateOf(source.optBoolean("enabled")) }
    var start by remember(source) { mutableStateOf(LocalTime.parse(source.getString("start"))) }
    var end by remember(source) { mutableStateOf(LocalTime.parse(source.getString("end"))) }
    var zone by remember(source) { mutableStateOf(source.getString("zone")) }
    var choose by remember { mutableStateOf(false) }
    fun pick(time: LocalTime, change: (LocalTime) -> Unit) {
        TimePickerDialog(
                context,
                { _, h, m -> change(LocalTime.of(h, m)) },
                time.hour,
                time.minute,
                true,
            )
            .show()
    }
    Group(tr("免打扰时段", "Quiet hours")) {
        Toggle(tr("开启免打扰", "Use quiet hours"), active) { active = it }
        Link(tr("开始", "Start"), caption = start.toString()) { pick(start) { start = it } }
        Link(tr("结束", "End"), caption = end.toString()) { pick(end) { end = it } }
        Link(tr("时区", "Time zone"), caption = zone) { choose = true }
    }
    Text(
        when {
            start == end -> tr("开始与结束时间不能相同", "Start and end must be different")
            start > end ->
                tr(
                    "从 $start 至次日 $end 仅保留站内记录，不补发提醒。",
                    "In-app only from $start until $end the next day.",
                )
            else -> tr("从 $start 至当日 $end 仅保留站内记录，不补发提醒。", "In-app only from $start until $end.")
        },
        Modifier.padding(vertical = 12.dp),
        color = if (start == end) MaterialTheme.colorScheme.error else secondary,
        fontSize = 14.sp,
    )
    Primary(tr("保存", "Save"), start != end && enabled) {
        save(
            obj(
                "enabled" to active,
                "zone" to zone,
                "start" to start.toString(),
                "end" to end.toString(),
            )
        )
    }
    if (choose) {
        var filter by remember { mutableStateOf("") }
        val zones = remember { ZoneId.getAvailableZoneIds().sorted() }
        AlertDialog(
            { choose = false },
            title = { Text(tr("时区", "Time zone")) },
            text = {
                Column {
                    OutlinedTextField(
                        filter,
                        { filter = it },
                        singleLine = true,
                        placeholder = { Text(tr("搜索", "Search")) },
                    )
                    LazyColumn(Modifier.heightIn(max = 320.dp)) {
                        items(zones.filter { it.contains(filter, true) }) { name ->
                            Text(
                                name,
                                Modifier.fillMaxWidth()
                                    .clickable {
                                        zone = name
                                        choose = false
                                    }
                                    .padding(vertical = 12.dp),
                            )
                        }
                    }
                }
            },
            confirmButton = { TextButton({ choose = false }) { Text(tr("取消", "Cancel")) } },
        )
    }
}

internal fun noticeService(data: JSONObject, planUnread: Int): JSONObject? {
    val latest =
        data.rows().firstOrNull {
            !it.str("scene").startsWith("plan.") && !it.str("scene").startsWith("outing.")
        }
    val unread =
        ((data.optJSONObject("counters")?.optInt("service_unread") ?: 0) - planUnread)
            .coerceAtLeast(0)
    if (unread == 0 && latest == null) return null
    return obj(
        "kind" to "center",
        "title" to tr("通知中心", "Notifications"),
        "preview" to (latest?.str("summary") ?: tr("查看服务通知", "View service notices")),
        "latest_at" to (latest?.str("sort_at") ?: data.str("server_time")),
        "unread" to unread,
    )
}

@Composable
internal fun RoomPolicy(nav: Navigation, page: Page) {
    val load = task()
    var state by remember { mutableStateOf<JSONObject?>(null) }
    suspend fun fetch() {
        state = Api.get(preferencePath + "?scope=room&scope_id=" + page.id)
    }
    LaunchedEffect(Unit) { load.run { fetch() } }
    Column {
        Bar(tr("消息通知", "Notifications"), nav::back)
        load.Status { load.launch { fetch() } }
        val current = state ?: return@Column
        val mode = current.optJSONObject("values")?.str("mode")
        Column(Modifier.padding(horizontal = 18.dp)) {
            val options =
                linkedMapOf(
                    "inherit" to tr("跟随账号设置", "Use account settings"),
                    "all" to tr("全部消息", "All messages"),
                    "mentions" to tr("仅提醒提到我", "Mentions only"),
                    "mute" to tr("消息免打扰", "Mute"),
                )
            options.forEach { (key, label) ->
                if (page.title != "direct" || key != "mentions")
                    Row(
                        Modifier.fillMaxWidth()
                            .clickable(enabled = !load.busy) {
                                load.launch {
                                    Api.put(
                                        "notifications/rooms/${page.id}/policy/",
                                        obj(
                                            "mode" to key,
                                            "expected_rev" to current.str("revision"),
                                            "membership_epoch" to current.str("membership_epoch"),
                                        ),
                                    )
                                    fetch()
                                }
                            }
                            .padding(vertical = 16.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(label, Modifier.weight(1f), fontSize = 17.sp)
                        if (key == mode) Icon(Icons.Outlined.Check, null, tint = pine)
                    }
            }
            Text(current.str("explanation"), color = secondary, fontSize = 14.sp)
            Link(tr("账号提醒", "Account alerts"), Icons.Outlined.Notifications) {
                nav.open("notice-settings")
            }
        }
    }
}
