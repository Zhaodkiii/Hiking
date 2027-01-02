@file:OptIn(coil.annotation.ExperimentalCoilApi::class)

package cn.zhaodk.hiking

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import android.text.format.Formatter
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.*
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import androidx.core.app.NotificationManagerCompat
import androidx.lifecycle.compose.LifecycleResumeEffect
import cn.zhaodk.hiking.core.*
import cn.zhaodk.hiking.recording.*
import coil.imageLoader
import java.io.File
import kotlinx.coroutines.*

@Composable
internal fun OptionsGroup(title: String, content: @Composable ColumnScope.() -> Unit) {
    if (title.isNotEmpty())
        Text(
            title,
            Modifier.padding(start = 19.dp, top = 23.dp, bottom = 8.dp),
            color = MaterialTheme.colorScheme.onSurfaceVariant.copy(.78f),
            fontSize = 16.sp,
            fontWeight = FontWeight.Medium,
        )
    Column(
        Modifier.fillMaxWidth()
            .clip(RoundedCornerShape(24.dp))
            .background(MaterialTheme.colorScheme.surface),
        content = content,
    )
}

@Composable
internal fun Setting(
    icon: ImageVector,
    title: String,
    detail: String = "",
    last: Boolean = false,
    arrow: Boolean = true,
    tall: Boolean = false,
    tap: (() -> Unit)? = null,
) {
    Row(
        Modifier.fillMaxWidth()
            .then(if (tap == null) Modifier else Modifier.clickable(onClick = tap))
            .heightIn(min = if (tall) 74.dp else 52.dp)
            .padding(horizontal = 18.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(icon, null, Modifier.size(21.dp), tint = MaterialTheme.colorScheme.primary)
        Spacer(Modifier.width(if (arrow) 15.dp else 8.dp))
        Text(title, Modifier.weight(1f), fontWeight = FontWeight.Normal, fontSize = 17.sp)
        Text(
            detail,
            fontSize = 14.sp,
            maxLines = 1,
            color = MaterialTheme.colorScheme.onSurface.copy(.56f),
            modifier = Modifier.widthIn(max = 139.dp),
        )
        if (tap != null && arrow)
            Icon(
                Icons.Default.ChevronRight,
                null,
                Modifier.size(21.dp),
                tint = Color.Gray.copy(.45f),
            )
    }
    if (!last)
        HorizontalDivider(
            Modifier.padding(start = 52.dp, end = 18.dp),
            color = MaterialTheme.colorScheme.onSurface.copy(.09f),
        )
}

private fun Context.cacheBytes(): List<Long> {
    fun File.bytes() = walkTopDown().filter { it.isFile }.sumOf { it.length() }
    return listOf(
        File(cacheDir, "public-routes").bytes(),
        imageLoader.diskCache?.size ?: 0L,
        File(cacheDir, "osm").bytes(),
        File(noBackupFilesDir, "offline-routes").bytes() +
            File(noBackupFilesDir, "trail.mbtiles").length(),
        File(filesDir, "hiking-photos").bytes(),
        File(cacheDir, "recent-chats").bytes(),
    )
}

@Composable
internal fun SettingsPage(screen: String, back: () -> Unit, push: (String) -> Unit) {
    val ctx = LocalContext.current
    val uri = LocalUriHandler.current
    val privacyPolicy = cn.zhaodk.hiking.explore.rememberPrivacyPolicy()
    val scope = rememberCoroutineScope()
    val session by Api.session.collectAsState()
    val owner = session?.optString("user_id")?.takeUnless { Api.guest }
    var confirm by remember { mutableStateOf(false) }
    var location by remember { mutableStateOf("") }
    var notifications by remember { mutableStateOf("") }
    var wifi by remember(owner) { mutableStateOf(owner?.let { ctx.wifiPhotosOnly(it) } ?: false) }
    var since by remember(owner) { mutableLongStateOf(owner?.let { ctx.backupSince(it) } ?: 0) }
    var storage by remember { mutableStateOf(emptyList<Long>()) }
    var selected by remember { mutableStateOf(setOf(0, 1, 2, 5)) }
    var confirmPurge by remember { mutableStateOf(false) }
    var clearing by remember { mutableStateOf(false) }
    val flow = remember(owner) { ctx.backupJobs(owner.orEmpty()) }
    val tasks by flow.collectAsState(initial = emptyList())
    fun bytes(total: Long) = Formatter.formatShortFileSize(ctx, total)
    fun size(i: Int) = storage.getOrNull(i)?.let(::bytes) ?: "…"
    fun go(id: String) {
        push(if (owner == null) "login" else id)
    }
    LifecycleResumeEffect(owner) {
        location =
            when {
                ctx.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) ==
                    PackageManager.PERMISSION_GRANTED -> "使用期间"
                ctx.checkSelfPermission(Manifest.permission.ACCESS_COARSE_LOCATION) ==
                    PackageManager.PERMISSION_GRANTED -> "大致位置"
                else -> "未授权"
            }
        notifications =
            when {
                NotificationManagerCompat.from(ctx).areNotificationsEnabled() -> "已开启"
                android.os.Build.VERSION.SDK_INT >= 33 &&
                    !ctx.getSharedPreferences("push.permission", 0).getBoolean("asked", false) ->
                    "未询问"
                else -> "未开启"
            }
        val job = scope.launch { storage = withContext(Dispatchers.IO) { ctx.cacheBytes() } }
        onPauseOrDispose { job.cancel() }
    }
    val title =
        when (screen) {
            "settings/location" -> "定位与隐私"
            "settings/privacy" -> "隐私设置"
            "settings/storage" -> "存储空间"
            "settings/cloud" -> "徒步云同步"
            "settings/about" -> "关于 在路上"
            else -> "设置"
        }
    val tint = if (isSystemInDarkTheme()) Color(0xff101512) else Color(0xfff0f5f3)
    Column(Modifier.fillMaxSize().background(tint).padding(horizontal = 16.dp)) {
        PageBar(title, back)
        Column(
            Modifier.fillMaxSize()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(bottom = 52.dp)
        ) {
            when (screen) {
                "settings/location" -> {
                    Spacer(Modifier.height(43.dp))
                    OptionsGroup("") {
                        Setting(Icons.Outlined.NearMe, "定位权限", location)
                        TextButton(
                            {
                                ctx.startActivity(
                                    Intent(
                                        Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                        Uri.parse("package:" + ctx.packageName),
                                    )
                                )
                            },
                            Modifier.padding(horizontal = 10.dp),
                        ) {
                            Text("打开 在路上 的系统设置")
                        }
                    }
                    listOf(
                            "什么时候会读取位置" to
                                "定位获准后，打开记录地图时，本应用会读取位置更新地图蓝点。轻点定位按钮可请求当前位置。开始或继续徒步后，应用通过前台服务持续记录路线。切换 App 或锁屏时仍可继续记录。暂停或结束会停止轨迹采集。",
                            "设备上保存了什么" to
                                "位置坐标、采样时间以及可用的海拔、精度和步数用于绘制轨迹、计算里程和爬升。活动和照片保存在本机应用的私有空间，卸载前请先导出或备份。",
                            "你主动选择备份时" to
                                "登录并开启徒步云同步后，在该账号下新开始并完成的活动会同步轨迹、标记、评价和照片。之前的本机活动可以在详情页单独加入同步。备份默认私密，发布路线、共享队伍位置需要另外操作。",
                        )
                        .forEach { (name, body) ->
                            OptionsGroup(name) {
                                Text(
                                    body,
                                    Modifier.padding(18.dp),
                                    fontSize = 15.sp,
                                    lineHeight = 23.sp,
                                )
                            }
                        }
                }
                "settings/privacy" -> {
                    Spacer(Modifier.height(43.dp))
                    OptionsGroup("") {
                        Setting(Icons.Outlined.NearMe, "定位与隐私") { push("settings/location") }
                        Setting(Icons.Outlined.Notifications, "消息通知", last = true) {
                            push("plan:notice-settings")
                        }
                    }
                    OptionsGroup("联系权限") {
                        Setting(
                            Icons.Outlined.PanTool,
                            "隐私与举报",
                            if (owner == null) "登录" else "",
                            last = true,
                        ) {
                            go("plan:privacy")
                        }
                    }
                }
                "settings/storage" -> {
                    val total = selected.sumOf { storage.getOrNull(it) ?: 0L }
                    OptionsGroup("可清理缓存") {
                        mapOf(0 to "公开页面", 1 to "图片", 2 to "在线地图", 5 to "近期聊天").forEach { (i, name)
                            ->
                            Setting(
                                if (i in selected) Icons.Default.CheckCircle
                                else Icons.Outlined.RadioButtonUnchecked,
                                name,
                                size(i),
                                i == 5,
                                arrow = false,
                                tall = true,
                            ) {
                                selected = if (i in selected) selected - i else selected + i
                            }
                        }
                        if (confirmPurge)
                            AlertDialog(
                                { confirmPurge = false },
                                title = { Text("清理所选缓存？") },
                                text = {
                                    Text("将清理约 " + bytes(total) + "。徒步记录、照片原件、离线线路和待同步任务都会保留。")
                                },
                                dismissButton = {
                                    TextButton({ confirmPurge = false }) { Text("取消") }
                                },
                                confirmButton = {
                                    TextButton({
                                        confirmPurge = false
                                        clearing = true
                                        val choices = selected
                                        scope.launch {
                                            try {
                                                storage =
                                                    withContext(Dispatchers.IO) {
                                                        if (0 in choices)
                                                            File(ctx.cacheDir, "public-routes")
                                                                .walkBottomUp()
                                                                .filter { it.isFile }
                                                                .forEach { it.delete() }
                                                        if (1 in choices) {
                                                            ctx.imageLoader.memoryCache?.clear()
                                                            ctx.imageLoader.diskCache?.clear()
                                                        }
                                                        if (5 in choices)
                                                            File(ctx.cacheDir, "recent-chats")
                                                                .listFiles()
                                                                ?.forEach { it.delete() }
                                                        if (2 in choices)
                                                            org.osmdroid.tileprovider.modules
                                                                .SqlTileWriter()
                                                                .apply {
                                                                    try {
                                                                        purgeCache()
                                                                    } finally {
                                                                        onDetach()
                                                                    }
                                                                }
                                                        ctx.cacheBytes()
                                                    }
                                            } catch (e: Exception) {
                                                if (e is CancellationException) throw e
                                                android.widget.Toast.makeText(
                                                        ctx,
                                                        "清理未完成，请稍后重试",
                                                        android.widget.Toast.LENGTH_SHORT,
                                                    )
                                                    .show()
                                            } finally {
                                                clearing = false
                                            }
                                        }
                                    }) {
                                        Text("清理", color = MaterialTheme.colorScheme.error)
                                    }
                                },
                            )
                        TextButton(
                            { confirmPurge = true },
                            enabled = total > 0 && !clearing,
                            modifier = Modifier.padding(horizontal = 10.dp),
                        ) {
                            Text("清理所选缓存  " + bytes(total), color = MaterialTheme.colorScheme.error)
                        }
                    }
                    Text(
                        "只统计本应用管理的可再下载内容。清理后，再次浏览可能消耗流量。实际可用空间由系统计算。",
                        Modifier.padding(horizontal = 18.dp, vertical = 8.dp),
                        fontSize = 13.sp,
                    )
                    OptionsGroup("保留在本机") {
                        Setting(Icons.Outlined.Map, "离线线路与底图", size(3)) { push("offline") }
                        Setting(Icons.Outlined.Image, "本机活动照片", size(4)) { push("history") }
                        Setting(
                            Icons.Outlined.CloudUpload,
                            "待同步任务",
                            tasks.count { !it.state.isFinished }.toString() + " 项",
                            true,
                        ) {
                            push("settings/cloud")
                        }
                    }
                    Text(
                        "清理缓存不会删除徒步记录、原始照片、导入文件、待传任务或离线下载。离线包和底图请单独管理。",
                        Modifier.padding(horizontal = 18.dp, vertical = 8.dp),
                        fontSize = 13.sp,
                        color = Color.Gray,
                    )
                    val (hits, misses) = CacheStats.counts()
                    OptionsGroup("本次运行 · 诊断") {
                        Row(Modifier.fillMaxWidth().padding(18.dp)) {
                            Text("缓存读取命中 / 未命中", Modifier.weight(1f))
                            Text("$hits / $misses", color = Color.Gray)
                        }
                    }
                }
                "settings/cloud" -> {
                    OptionsGroup("账号同步") {
                        if (owner == null) {
                            Setting(Icons.Outlined.Cloud, "登录后可以开启同步及恢复。", last = true) {
                                push("login")
                            }
                        } else if (since == 0L) {
                            TextButton(
                                {
                                    ctx.enableBackup(owner, true)
                                    since = ctx.backupSince(owner)
                                    push("cloud")
                                },
                                Modifier.fillMaxWidth().heightIn(min = 52.dp),
                                contentPadding = PaddingValues(horizontal = 19.dp),
                            ) {
                                Icon(Icons.Outlined.CloudDownload, null, Modifier.size(26.dp))
                                Text(
                                    "开启同步并恢复",
                                    Modifier.weight(1f).padding(start = 13.dp),
                                    fontSize = 17.sp,
                                )
                            }
                        } else {
                            Row(
                                Modifier.padding(horizontal = 19.dp, vertical = 3.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text("徒步云同步", Modifier.weight(1f), fontSize = 17.sp)
                                TrailSwitch(
                                    true,
                                    {
                                        ctx.enableBackup(owner, false)
                                        since = 0L
                                    },
                                )
                            }
                            HorizontalDivider(color = Color.Gray.copy(.14f))
                            Setting(Icons.Outlined.CloudDownload, "云端记录与恢复", last = true) {
                                push("cloud")
                            }
                        }
                    }
                    if (owner != null)
                        OptionsGroup("照片上传") {
                            Row(
                                Modifier.padding(horizontal = 19.dp, vertical = 3.dp),
                                verticalAlignment = Alignment.CenterVertically,
                            ) {
                                Text("仅使用 Wi-Fi 上传照片", Modifier.weight(1f), fontSize = 17.sp)
                                TrailSwitch(
                                    wifi,
                                    {
                                        ctx.setWifiPhotosOnly(owner, it)
                                        wifi = it
                                    },
                                )
                            }
                        }
                    OptionsGroup("同步范围") {
                        Text(
                            "开启后，活动结束后自动同步轨迹、标记、评价和照片。之前仅保存在本机的活动可在详情中单独加入同步。登录同一账号并开启同步后，可以从云端恢复已确认的活动。",
                            Modifier.padding(horizontal = 19.dp, vertical = 14.dp),
                            fontSize = 15.sp,
                            lineHeight = 22.sp,
                        )
                        HorizontalDivider(
                            Modifier.padding(horizontal = 19.dp),
                            color = Color.Gray.copy(.16f),
                        )
                        Text(
                            "断网时仍可记录，待同步活动留在本机。网络恢复后继续。关闭同步会取消等待中的自动备份，云端记录保留。",
                            Modifier.padding(horizontal = 19.dp, vertical = 14.dp),
                            fontSize = 15.sp,
                            lineHeight = 22.sp,
                        )
                    }
                    if (since > 0)
                        OptionsGroup("同步状态") {
                            Setting(
                                Icons.Outlined.CloudUpload,
                                "待同步任务",
                                tasks.count { !it.state.isFinished }.toString() + " 项",
                                last = true,
                            )
                        }
                }
                "settings/about" -> {
                    Image(
                        painterResource(R.drawable.app_icon),
                        null,
                        Modifier.align(Alignment.CenterHorizontally)
                            .padding(top = 42.dp, bottom = 18.dp)
                            .size(90.dp)
                            .clip(RoundedCornerShape(22.dp)),
                    )
                    Text(
                        "在路上 · OnTrail",
                        Modifier.align(Alignment.CenterHorizontally),
                        fontWeight = FontWeight.Bold,
                        fontSize = 22.sp,
                    )
                    Text(
                        BuildConfig.VERSION_NAME,
                        Modifier.align(Alignment.CenterHorizontally).padding(12.dp),
                    )
                    OptionsGroup("") {
                        Setting(Icons.Outlined.Description, "用户协议") { uri.openUri(terms) }
                        Setting(Icons.Outlined.Lock, "隐私政策", last = true) { privacyPolicy() }
                    }
                    if (session != null && owner == null)
                        TextButton({ confirm = true }, Modifier.fillMaxWidth()) {
                            Text("退出登录", color = MaterialTheme.colorScheme.error)
                        }
                }
                else -> {
                    OptionsGroup("账号与隐私") {
                        Setting(
                            Icons.Outlined.VerifiedUser,
                            "账号与安全",
                            if (owner == null) "未登录" else currentLoginMethod(),
                        ) {
                            go("identities")
                        }
                        Setting(Icons.Outlined.PanTool, "隐私设置", last = true) {
                            push("settings/privacy")
                        }
                    }
                    OptionsGroup("徒步与数据") {
                        Setting(Icons.Outlined.NearMe, "定位权限", location) {
                            push("settings/location")
                        }
                        Setting(
                            Icons.Outlined.Cloud,
                            "徒步云同步",
                            if (owner == null) "未登录" else if (since > 0) "已开启" else "已关闭",
                        ) {
                            push("settings/cloud")
                        }
                        Setting(
                            Icons.Outlined.Storage,
                            "存储空间",
                            if (storage.isEmpty()) "…"
                            else "缓存 " + bytes(storage.take(3).sum() + storage[5]),
                            true,
                        ) {
                            push("settings/storage")
                        }
                    }
                    OptionsGroup("通知") {
                        Setting(Icons.Outlined.Notifications, "消息通知", notifications, true) {
                            push("plan:notice-settings")
                        }
                    }
                    OptionsGroup("关于") {
                        Setting(Icons.Outlined.Description, "用户协议") { uri.openUri(terms) }
                        Setting(Icons.Outlined.Lock, "隐私政策") { privacyPolicy() }
                        Setting(
                            Icons.Outlined.Landscape,
                            "关于 在路上",
                            BuildConfig.VERSION_NAME,
                            true,
                        ) {
                            push("settings/about")
                        }
                    }
                    Icon(
                        Icons.Outlined.Landscape,
                        null,
                        Modifier.align(Alignment.CenterHorizontally).padding(26.dp).size(38.dp),
                        tint = MaterialTheme.colorScheme.primary.copy(.32f),
                    )
                    if (session != null && owner == null)
                        TextButton({ confirm = true }, Modifier.fillMaxWidth()) {
                            Text("退出登录", color = MaterialTheme.colorScheme.error)
                        }
                }
            }
        }
    }
    if (confirm)
        AlertDialog(
            { confirm = false },
            title = { Text("退出登录？") },
            text = { Text("本机记录将保留在原账号下。") },
            confirmButton = {
                TextButton({
                    confirm = false
                    scope.launch {
                        runCatching { Api.logout() }
                        back()
                    }
                }) {
                    Text("退出登录")
                }
            },
            dismissButton = { TextButton({ confirm = false }) { Text("取消") } },
        )
}

@Composable
internal fun TrailSwitch(checked: Boolean, change: (Boolean) -> Unit) =
    TrailSwitch(checked, true, change)

@Composable
internal fun TrailSwitch(checked: Boolean, enabled: Boolean, change: (Boolean) -> Unit) {
    val track by
        animateColorAsState(
            if (checked) MaterialTheme.colorScheme.primary else Color.Gray.copy(.38f),
            label = "switch track",
        )
    val shift by
        animateDpAsState(if (checked) 27.dp else 2.dp, spring(.84f, 560f), label = "switch thumb")
    Box(
        Modifier.size(64.dp, 46.dp)
            .toggleable(
                value = checked,
                enabled = enabled,
                role = Role.Switch,
                onValueChange = change,
            ),
        contentAlignment = Alignment.Center,
    ) {
        Box(
            Modifier.size(64.dp, 28.dp).background(track, CircleShape),
            contentAlignment = Alignment.CenterStart,
        ) {
            Box(
                Modifier.offset { IntOffset(shift.roundToPx(), 0) }
                    .size(35.dp, 24.dp)
                    .shadow(1.dp, CircleShape)
                    .background(Color.White)
            )
        }
    }
}
