package cn.zhaodk.hiking.social

import android.Manifest.permission.ACCESS_COARSE_LOCATION
import android.Manifest.permission.ACCESS_FINE_LOCATION
import android.content.Context
import android.content.pm.PackageManager.PERMISSION_GRANTED
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Bundle
import android.os.Looper
import android.os.SystemClock
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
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
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.explore.LatLon
import cn.zhaodk.hiking.recording.Fix
import cn.zhaodk.hiking.explore.MapPin
import cn.zhaodk.hiking.explore.TrailMap
import java.time.*
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.conflate
import org.json.JSONObject

@Composable
internal fun JoinTeam(nav: Navigation, initial: String) {
    var code by remember { mutableStateOf(initial) }
    var preview by remember { mutableStateOf<JSONObject?>(null) }
    val load = task()
    var scan by remember { mutableStateOf(false) }
    var scanned by remember { mutableStateOf(false) }
    val token = teamInviteCode(code) ?: code.trim().removePrefix("hiking://invite/")
    val isCode = token.matches(Regex("[0-9]{6}"))
    val valid = isCode || token.matches(Regex("[0-9a-f-]{36}\\.[0-9a-f]{64}"))
    fun submit(action: String) =
        load.launch {
            if ((Api.userId == null || Api.guest) && (isCode || action != "preview")) {
                nav.login()
                return@launch
            }
            if (isCode)
                preview =
                    Api.post(CHAT + "plan-live/join/", obj("code" to token, "action" to action))
            else if (action == "preview")
                preview = Api.post("hiking/invites/preview/", obj("token" to token))
            else
                nav.plan(
                    Api.post("hiking/invites/redeem/", obj("token" to token)).getString("plan_id")
                )
        }
    LaunchedEffect(initial) {
        if (initial.isNotBlank() && valid && (!isCode || Api.userId != null && !Api.guest))
            submit("preview")
    }
    LaunchedEffect(scanned) {
        if (scanned) {
            scanned = false
            if (valid) submit("preview")
        }
    }
    LaunchedEffect(preview?.str("status"), token) {
        if (isCode && preview?.str("status") == "pending")
            while (isActive) {
                delay(7000)
                if (!load.busy) submit("status")
            }
    }
    if (scan)
        TeamScanner({ scan = false }) { value ->
            scan = false
            code = value
            preview = null
            scanned = true
        }
    Column {
        Bar("输入队伍码", nav::back) {
            IconButton({ scan = true }, enabled = !load.busy) {
                Icon(Icons.Outlined.QrCodeScanner, "扫码加入", tint = pine)
            }
        }
        load.Status()
        Column(
            Modifier.verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 24.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            TextField(
                code,
                {
                    code = it.take(512)
                    preview = null
                },
                Modifier.fillMaxWidth(),
                singleLine = true,
                placeholder = { Text("六位队伍码或粘贴邀请链接", fontSize = 19.sp) },
                colors =
                    TextFieldDefaults.colors(
                        focusedContainerColor = Color.Transparent,
                        unfocusedContainerColor = Color.Transparent,
                    ),
                textStyle = LocalTextStyle.current.copy(fontSize = 20.sp),
                enabled = !load.busy,
            )
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                TextButton({ submit("preview") }, enabled = valid && !load.busy) {
                    Text("查看队伍", fontSize = 16.sp)
                }
                TextButton({ scan = true }, enabled = !load.busy) { Text("扫码加入", fontSize = 16.sp) }
            }
            preview?.let { p ->
                Landscape(p.optInt("count"))
                Text(p.tripName(), fontSize = 25.sp, fontWeight = FontWeight.Bold)
                Text(
                    listOf(
                            p.str("leader_name"),
                            p.str("route_title"),
                            p.str("public_meet_area"),
                            p.tripDate("starts_at")?.toString().orEmpty(),
                        )
                        .filter { it.isNotEmpty() }
                        .joinToString(" · ")
                )
                when (p.str("status")) {
                    "pending" -> {
                        Text("申请待审核")
                        TextButton({ submit("status") }) { Text("刷新进度") }
                        TextButton({ submit("withdraw") }) { Text("撤回申请") }
                    }
                    "member" -> Primary("查看我的队伍", !load.busy) {
                        load.launch { nav.enterTeam(p.getString("plan_id")) }
                    }
                    "rejected" -> Text("申请未通过")
                    else -> Primary(if (isCode) "申请加入" else "查看行程", !load.busy) { submit("apply") }
                }
            }
        }
    }
}

@Composable
internal fun TeamLive(nav: Navigation, id: String, invite: Boolean = false) {
    var showInvite by remember { mutableStateOf(invite) }
    val base = CHAT + "plan-live/$id/"
    val load = task()
    val change = task()
    val clipboard = LocalClipboardManager.current
    var state by remember { mutableStateOf<JSONObject?>(null) }
    var ask by remember { mutableStateOf<Triple<String, String, String?>?>(null) }
    suspend fun fetch() {
        state = Api.get(base)
    }
    LaunchedEffect(id) { load.run { fetch() } }
    Column {
        Bar("队伍详情", nav::back) {
            IconButton({ load.launch { fetch() } }) { Icon(Icons.Outlined.Refresh, "刷新") }
        }
        load.Status { load.launch { fetch() } }
        change.Status()
        val team = state ?: return@Column
        val leader = team.str("role") == "leader"
        val room = team.str("room_id")
        val members = team.rows("members")
        val ended = team.str("lifecycle") == "ended"
        val code = team.str("code")
        if (showInvite && leader && !ended)
            InviteSheet(team, { showInvite = false }) { action, target ->
                ask =
                    Triple(
                        when (action) {
                            "refresh_code" -> if (code.isBlank()) "获取队伍码" else "更换后旧码将失效"
                            "approve" -> "同意加入"
                            "reject" -> "拒绝申请"
                            else -> "撤销后此码将失效"
                        },
                        action,
                        target,
                    )
            }
        LaunchedEffect(showInvite, leader, ended) {
            if (showInvite && leader && !ended)
                while (isActive) {
                    delay(10000)
                    if (!load.busy && !change.busy && ask == null) load.launch { fetch() }
                }
        }
        Column(
            Modifier.verticalScroll(rememberScrollState()).padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(13.dp),
        ) {
            Text(team.tripName(), fontSize = 28.sp, fontWeight = FontWeight.Bold)
            Text(
                listOf("day", "departure", "meeting")
                    .map { team.str(it) }
                    .filter { it.isNotBlank() }
                    .joinToString("  ·  "),
                color = secondary,
            )
            Landscape(members.size)
            Link("队伍聊天", Icons.Outlined.Forum) { nav.room(room) }
            if (ended) {
                Text("行程已结束")
                return@Column
            }
            Link("队友位置", Icons.Outlined.Map) { nav.go(Page("positions", room)) }
            Link("队伍卡片", Icons.Outlined.Assignment) { nav.go(Page("cards", id)) }
            if (team.str("route_title").isNotEmpty()) {
                Text(team.str("route_title"), fontSize = 18.sp, fontWeight = FontWeight.Bold)
                if (!team.optBoolean("adopted_by_me"))
                    TextButton({ ask = Triple("采用这条线路", "adopt", null) }) { Text("采用线路") }
            }
            if (leader) {
                Link(
                    "邀请队友",
                    Icons.Outlined.QrCode,
                    if (code.isNotBlank()) "队伍码 $code · ${stamp(team.str("code_expires_at"))} 前有效"
                    else "分享邀请二维码",
                ) {
                    showInvite = true
                }
                if (code.isNotBlank())
                    TextButton({ clipboard.setText(AnnotatedString(code)) }) { Text("复制队伍码") }
                team.rows("requests").forEach { request ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(request.str("name") + " 申请加入", Modifier.weight(1f))
                        TextButton({ ask = Triple("同意加入", "approve", request.str("id")) }) {
                            Text("同意")
                        }
                        TextButton({ ask = Triple("拒绝申请", "reject", request.str("id")) }) {
                            Text("拒绝")
                        }
                    }
                }
            }
            Text("队友（${members.size}）", fontWeight = FontWeight.Bold)
            members.forEach { person ->
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Box(
                        Modifier.clickable(
                            enabled =
                                validId(person.str("id")) && person.str("id") != team.str("my_id")
                        ) {
                            nav.go(Page("person", person.str("id"), room))
                        }
                    ) {
                        Portrait(
                            person.str("name"),
                            person.str("avatar_url"),
                            size = 36,
                            look = person.optJSONObject("avatar_look"),
                        )
                    }
                    Text(
                        person.str("name") + (if (person.str("role") == "leader") " · 队长" else ""),
                        Modifier.weight(1f),
                    )
                    if (leader && person.str("id") != team.str("my_id")) {
                        TextButton({
                            ask =
                                Triple("向 ${person.str("name")} 移交队长", "transfer", person.str("id"))
                        }) {
                            Text("移交")
                        }
                        TextButton({
                            ask = Triple("移除 ${person.str("name")}", "remove", person.str("id"))
                        }) {
                            Text("移除")
                        }
                    }
                }
            }
            if (team.str("transfer_to").isNotEmpty()) {
                if (leader) Link("取消移交") { ask = Triple("取消队长移交", "cancel_transfer", null) }
                if (team.str("transfer_to") == team.str("my_id")) {
                    Link("接受移交") { ask = Triple("成为队长", "accept_transfer", null) }
                    Link("拒绝移交") { ask = Triple("拒绝移交", "decline_transfer", null) }
                }
            }
            if (leader) {
                Link(if (team.optBoolean("map_enabled")) "关闭地图展示" else "在附近地图展示队伍") {
                    ask =
                        Triple(
                            if (team.optBoolean("map_enabled")) "停止公开队伍位置"
                            else "允许附近的人在地图找到你的队伍并申请加入",
                            "map_visibility",
                            null,
                        )
                }
                Link("延长行程") { ask = Triple("延长行程一天", "extend", null) }
                Link("结束行程") { ask = Triple("结束该队伍全员行程", "end", null) }
            } else Link("退出队伍") { ask = Triple("退出队伍", "leave", null) }
        }
        ask?.let { (label, action, target) ->
            Confirm("$label？", team.tripName(), { ask = null }) {
                ask = null
                change.launch {
                    val command =
                        obj(
                            "action" to action,
                            "target_id" to target,
                            "expected_member_revision" to team.getInt("member_revision"),
                            "expected_itinerary_revision" to team.getInt("itinerary_revision"),
                        )
                    if (action == "map_visibility")
                        command.put("map_visible", !team.optBoolean("map_enabled"))
                    if (action == "adopt")
                        command.put("route_revision", team.getInt("route_revision"))
                    state = Api.post(base, command)
                    if (action == "revoke_code") showInvite = false
                    if (action == "leave" || action == "end") nav.back()
                }
            }
        }
    }
}

@Suppress("MissingPermission")
internal fun locationFlow(context: Context) =
    callbackFlow<Location> {
            check(context.checkSelfPermission(ACCESS_FINE_LOCATION) == PERMISSION_GRANTED) {
                "需要精确定位权限"
            }
            val manager = context.getSystemService(Context.LOCATION_SERVICE) as LocationManager
            check(manager.isProviderEnabled(LocationManager.GPS_PROVIDER)) { "请打开系统定位" }
            val callback =
                object : LocationListener {
                    override fun onLocationChanged(location: Location) {
                        trySend(location)
                    }

                    override fun onProviderDisabled(provider: String) {
                        close(IllegalStateException("定位已关闭"))
                    }

                    override fun onProviderEnabled(provider: String) {}

                    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
                }
            manager.requestLocationUpdates(
                LocationManager.GPS_PROVIDER,
                3000L,
                0f,
                callback,
                Looper.getMainLooper(),
            )
            awaitClose { manager.removeUpdates(callback) }
        }
        .conflate()

// Fresh GPS only. A permission prompt is not itself authorization to share.
internal suspend fun share(
    context: Context,
    team: JSONObject,
    minutes: Int,
    route: () -> List<List<LatLon>> = { emptyList() },
    onExpiry: (Instant) -> Unit = {},
    authorized: () -> Boolean = { true },
    onStatus: (String) -> Unit,
) {
    val base = CHAT + "teams/${team.getString("plan_id")}/live/"
    val revision = team.getInt("member_revision")
    val owner = Api.userId ?: return
    var session: String? = null
    if (!authorized()) return
    try {
        val input =
            obj(
                "client_session_id" to uuid(),
                "policy_version" to 1,
                "takeover" to false,
                "mode" to "fixed",
                "duration_minutes" to minutes,
                "member_revision" to revision,
                "itinerary_revision" to team.getInt("itinerary_revision"),
            )
        val lease = Api.post(base, input)
        session = lease.getString("session_id")
        val interval = lease.optInt("interval_seconds", 60).coerceAtLeast(60) * 1000L
        val deadline = instant(lease.getString("lease_until")) ?: error("共享授权已过期")
        val server = instant(lease.str("server_time")) ?: Instant.now()
        val remaining = Duration.between(server, deadline).toMillis().coerceAtMost(minutes * 60_000L)
        onExpiry(Instant.now().plusMillis(remaining))
        var sent = 0L
        var stopped: Fix? = null
        var seq = 0L
        onStatus("等待有效 GPS 定位")
        withTimeoutOrNull(remaining) {
            locationFlow(context).collect { fix ->
                if (
                    Api.userId != owner || !authorized() ||
                        context.checkSelfPermission(ACCESS_FINE_LOCATION) != PERMISSION_GRANTED
                )
                    throw CancellationException()
                if (
                    fix.accuracy <= 0 ||
                        fix.accuracy > 100 ||
                        SystemClock.elapsedRealtimeNanos() - fix.elapsedRealtimeNanos >
                            30_000_000_000L ||
                        fix.time - sent < interval
                )
                    return@collect
                val point = Fix(fix.latitude, fix.longitude, fix.time, fix.accuracy.toDouble())
                if (point.accuracy > 30 || (stopped?.meters(point) ?: 0.0) > 30) stopped = null
                if (stopped == null && point.accuracy <= 30) stopped = point
                val heading = fix.bearing.toDouble().takeIf {
                    fix.hasBearing() && fix.speed > .8f && it >= 0 && it < 360
                }
                val lines = route()
                val progress = withContext(Dispatchers.Default) { teamProgress(point, lines) }
                if (!authorized()) throw CancellationException()
                Api.put(
                    "$base$session/",
                    obj(
                        "generation" to lease.getLong("generation"),
                        "seq" to (++seq).toString(),
                        "sampled_at" to Instant.ofEpochMilli(fix.time).toString(),
                        "member_revision" to revision,
                        "point" to obj("lon" to fix.longitude, "lat" to fix.latitude),
                        "accuracy_m" to point.accuracy,
                        "heading_deg" to heading,
                        "progress" to progress,
                        "stationary" to stopped?.let { point.seconds(it) >= 180 },
                    ),
                )
                sent = fix.time
                onStatus("已共享 · 精度 ${fix.accuracy.toInt()} 米")
            }
        }
    } finally {
        if (session != null && Api.userId == owner)
            withContext(NonCancellable + cn.zhaodk.hiking.core.AccountScope(owner)) {
                try {
                    Api.delete("$base$session/")
                } catch (_: Exception) {
                    onStatus("已停止采集，远端标记将在授权过期后清除")
                }
            }
    }
}

internal fun teamPinPayload(
    id: String,
    route: String,
    point: Pair<Double, Double>,
    label: String,
    sampled: Instant,
): JSONObject {
    require(validId(route) && point.first in -90.0..90.0 && point.second in -180.0..180.0)
    require(label.trim().length <= 128)
    return obj(
        "client_message_id" to id,
        "kind" to "team_pin",
        "pin" to
            obj(
                "source" to "manual",
                "point" to obj("lat" to point.first, "lon" to point.second),
                "label" to label.trim().ifBlank { "集合点" },
                "sampled_at" to sampled.toString(),
                "route_version_id" to route,
            ),
    )
}

@Composable
internal fun TeamPinForm(room: JSONObject, dismiss: () -> Unit, sent: () -> Unit) {
    val context = LocalContext.current
    val route = room.optJSONObject("team")?.str("route_version_id").orEmpty()
    var location by remember(route) { mutableStateOf<Pair<Double, Double>?>(null) }
    var label by remember { mutableStateOf("") }
    var lines by remember(route) { mutableStateOf<List<List<Pair<Double, Double>>>>(emptyList()) }
    val action = task()
    val user = Api.userId
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { dismiss() }
    LaunchedEffect(route) {
        if (validId(route))
            try {
                val data = Api.get("hiking/route-versions/$route/")
                val model = cn.zhaodk.hiking.explore.Route(data)
                lines = model.preview
                lines = cn.zhaodk.hiking.explore.RouteStore(context).reference(model)
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                action.problem = "未能完整加载参考线路，请核实所选位置。"
            }
    }
    var pending by remember(location, label) { mutableStateOf<JSONObject?>(null) }
    androidx.compose.ui.window.Dialog(
        { if (!action.busy) dismiss() },
        properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Surface(Modifier.fillMaxSize()) {
            Column(Modifier.imePadding().statusBarsPadding().navigationBarsPadding()) {
                Bar("在地图选点", dismiss)
                action.Status()
                TrailMap(
                    Modifier.weight(1f).fillMaxWidth(),
                    lines = lines,
                    pins =
                        location
                            ?.let { listOf(MapPin("pin", it, label.ifBlank { "集合点" })) }
                            .orEmpty(),
                    onTap = { if (!action.busy) location = it },
                )
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text("点按地图选择一个位置，仅发送给当前队伍。", color = secondary, fontSize = 14.sp)
                    OutlinedTextField(
                        label,
                        { if (it.length <= 128) label = it },
                        Modifier.fillMaxWidth(),
                        label = { Text("位置名称（选填）") },
                        singleLine = true,
                        enabled = !action.busy,
                    )
                    Primary(
                        "发送给队员",
                        !action.busy && location != null && user != null && validId(route),
                    ) {
                        action.launch {
                            withContext(
                                cn.zhaodk.hiking.core.AccountScope(user ?: error("请重新登录"))
                            ) {
                                val base = CHAT + "rooms/" + room.getString("room_id") + "/"
                                val latest = Api.get(base)
                                check(
                                    "team_pin" in latest.options("capabilities") &&
                                        route ==
                                            latest.optJSONObject("team")?.str("route_version_id")
                                ) {
                                    "行程已变化，请重新选点"
                                }
                                val body =
                                    pending
                                        ?: teamPinPayload(
                                                uuid(),
                                                route,
                                                requireNotNull(location),
                                                label,
                                                Instant.now(),
                                            )
                                            .also { pending = it }
                                Api.post(
                                    base + "messages/",
                                    body,
                                    body.getString("client_message_id"),
                                )
                                sent()
                            }
                        }
                    }
                }
            }
        }
    }
}
