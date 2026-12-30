package cn.zhaodk.hiking.social

import android.Manifest.permission.ACCESS_COARSE_LOCATION
import android.Manifest.permission.ACCESS_FINE_LOCATION
import android.content.Context
import android.content.pm.PackageManager.PERMISSION_GRANTED
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import cn.zhaodk.hiking.core.AccountScope
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.explore.MapFocus
import cn.zhaodk.hiking.explore.MapPin
import cn.zhaodk.hiking.explore.RouteStore
import cn.zhaodk.hiking.explore.TrailMap
import java.time.*
import kotlin.math.floor
import kotlinx.coroutines.*
import org.json.JSONObject

internal fun insideVerifiedArea(
    latitude: Double,
    longitude: Double,
    rings: List<List<Pair<Double, Double>>>,
): Boolean {
    if (latitude !in -90.0..90.0 || longitude !in -180.0..180.0) return false
    var inside = false
    for (ring in rings) {
        if (ring.size < 4 || ring.first() != ring.last()) return false
        var a = ring.first()
        for (b in ring.drop(1)) {
            if (
                (a.first > latitude) != (b.first > latitude) &&
                    longitude <
                        (b.second - a.second) * (latitude - a.first) / (b.first - a.first) +
                            a.second
            )
                inside = !inside
            a = b
        }
    }
    return inside
}

internal fun placeSample(avatar: Boolean, lat: Double, lon: Double): JSONObject =
    if (avatar) obj("point" to obj("lat" to lat, "lon" to lon))
    else obj("area_key" to "g:${floor(lon*100).toInt()}:${floor(lat*100).toInt()}")

internal suspend fun publishPlaceLocation(
    context: Context,
    room: JSONObject,
    rings: List<List<Pair<Double, Double>>>,
    avatar: Boolean,
    status: (String) -> Unit,
) {
    val user = Api.userId ?: return
    val revision = room.getInt("boundary_revision")
    val id = room.getString("room_id")
    val path = CHAT + if (avatar) "rooms/$id/avatar-shares/" else "presence/sessions/"
    val input =
        obj(
            "client_session_id" to uuid(),
            "takeover" to false,
            "policy_version" to 1,
            "boundary_revision" to revision,
            "room_id" to id.takeUnless { avatar },
        )
    withContext(AccountScope(user)) {
        val session = Api.post(path, input)
        val url = path + session.getString("session_id") + "/"
        var sent = 0L
        var seq = 0L
        try {
            val interval = session.getInt("interval_seconds").coerceAtLeast(30) * 1000L
            status("等待有效 GPS 定位")
            locationFlow(context).collect { fix ->
                check(context.checkSelfPermission(ACCESS_FINE_LOCATION) == PERMISSION_GRANTED) {
                    "已停止定位"
                }
                if (
                    fix.accuracy !in 0.01f..100f ||
                        System.currentTimeMillis() - fix.time !in -10000L..30000L
                )
                    return@collect
                check(insideVerifiedArea(fix.latitude, fix.longitude, rings)) { "已离开地点边界，停止共享" }
                if (fix.time - sent < interval) return@collect
                val body =
                    placeSample(avatar, fix.latitude, fix.longitude)
                        .put("generation", session.getLong("generation"))
                        .put("seq", (++seq).toString())
                        .put("sampled_at", Instant.ofEpochMilli(fix.time).toString())
                        .put("boundary_revision", revision)
                        .put("accuracy_band", if (fix.accuracy <= 50) "good" else "medium")
                Api.put(url, body)
                sent = fix.time
                status(if (avatar) "正在共享头像位置" else "正在参与匿名统计")
            }
        } finally {
            withContext(NonCancellable) {
                try {
                    Api.delete(url)
                } catch (_: Exception) {
                    status("已停止采集，远端标记将在授权到期后移除")
                }
            }
        }
    }
}

@Composable
internal fun PlacePresence(nav: Navigation, id: String) {
    val context = LocalContext.current
    val load = task()
    var room by remember { mutableStateOf<JSONObject?>(null) }
    var rings by remember { mutableStateOf<List<List<Pair<Double, Double>>>>(emptyList()) }
    var points by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var presence by remember { mutableStateOf<JSONObject?>(null) }
    var focus by remember { mutableStateOf<MapFocus?>(null) }
    var sharing by remember { mutableStateOf("") }
    var status by remember { mutableStateOf("") }
    var ask by remember { mutableStateOf("") }
    var pending by remember { mutableStateOf("") }
    var now by remember { mutableStateOf(Instant.now()) }
    val caps = room?.options("capabilities").orEmpty()
    val buffer = remember(id) { PositionAccumulator(id, false) }
    val path = CHAT + "rooms/$id/"
    val permission =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
            grants ->
            if (grants[ACCESS_FINE_LOCATION] == true) ask = pending else status = "未获得精确定位权限"
        }
    fun prepare(mode: String) {
        if (context.checkSelfPermission(ACCESS_FINE_LOCATION) == PERMISSION_GRANTED) ask = mode
        else {
            pending = mode
            permission.launch(arrayOf(ACCESS_COARSE_LOCATION, ACCESS_FINE_LOCATION))
        }
    }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { sharing = "" }
    LaunchedEffect(id) {
        load.run {
            val detail = Api.get(path)
            room = detail
            val dest = detail.getString("destination_id")
            val row =
                Api.get("hiking/spatial-catalog/?destinations=$dest").rows().single {
                    it.str("id") == dest
                }
            focus = MapFocus(row.getDouble("center_lat") to row.getDouble("center_lon"), 12.0)
            if (
                detail.has("boundary_revision") &&
                    row.optInt("boundary_revision") == detail.getInt("boundary_revision")
            ) {
                rings =
                    RouteStore(context).geometry(dest, row.getJSONObject("boundary_object"), true)
            }
        }
    }
    LaunchedEffect(caps) {
        if ("avatar" in caps)
            observe(id, positionsOnly = true) { frame ->
                buffer.frame(frame)?.let { points = it }
                if (buffer.revoked) {
                    sharing = ""
                    room = null
                    presence = null
                    status = "位置查看权限已失效"
                    cancel()
                }
            }
    }
    LaunchedEffect(caps) {
        while (caps.isNotEmpty() && isActive && !buffer.revoked) {
            try {
                if ("presence" in caps) presence = Api.get(path + "presence/")
                if ("avatar" in caps)
                    buffer.snapshot(Api.get(path + "avatar-shares/"))?.let { points = it }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (e is cn.zhaodk.hiking.core.ApiError && e.status in setOf(401, 403, 404)) {
                    points = emptyList()
                    sharing = ""
                    room = null
                }
                presence = null
                status = e.message.orEmpty()
            }
            delay(30_000)
        }
    }
    LaunchedEffect(sharing) {
        val mode = sharing
        if (mode != "") {
            try {
                publishPlaceLocation(
                    context.applicationContext,
                    room ?: return@LaunchedEffect,
                    rings,
                    mode == "avatar",
                ) {
                    status = it
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                status = e.message.orEmpty()
            } finally {
                if (sharing == mode) sharing = ""
            }
        }
    }
    LaunchedEffect(Unit) {
        while (isActive) {
            now = Instant.now()
            delay(1000)
        }
    }
    val avatars = points.filter { instant(it.str("expires_at"))?.isAfter(now) == true }
    val pins =
        (avatars + presence?.rows("areas").orEmpty()).mapIndexedNotNull { i, item ->
            val center = item.optJSONObject("center") ?: return@mapIndexedNotNull null
            MapPin(
                item.str("session_id").ifBlank { "area$i" },
                center.getDouble("lat") to center.getDouble("lon"),
                item.optJSONObject("author")?.str("name")
                    ?: item.str("name") + " " + item.str("range"),
            )
        }
    Column {
        Bar(room?.str("title") ?: "现场地图", nav::back)
        load.Status()
        TrailMap(Modifier.weight(1f).fillMaxWidth(), lines = rings, pins = pins, focus = focus)
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            val count = presence?.str("range").orEmpty()
            Text(
                if (count.isBlank()) "现场人数暂不足以统计" else "现场约 $count 人",
                fontWeight = FontWeight.Bold,
                fontSize = 17.sp,
            )
            LazyRow {
                items(pins) { pin ->
                    TextButton({ focus = MapFocus(pin.point, 16.0) }) { Text(pin.label) }
                }
            }
            if (status.isNotBlank()) Text(status, fontSize = 14.sp, color = secondary)
            if (sharing.isBlank())
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if ("presence" in caps)
                        Primary("参与匿名统计", rings.isNotEmpty()) { prepare("anonymous") }
                    if ("avatar" in caps)
                        Primary("共享头像位置", rings.isNotEmpty()) { prepare("avatar") }
                }
            else
                Primary("停止共享") {
                    sharing = ""
                    status = "已停止共享"
                }
        }
    }
    if (ask != "")
        Confirm(
            if (ask == "avatar") "共享头像位置？" else "参与匿名统计？",
            (if (ask == "avatar") "精确 GPS 坐标将上传至服务端，现场地图将显示你的头像和位置。" else "仅上传所在区域的网格编号，不上传精确坐标。") +
                "离开此页、进入后台或离开地点范围将停止共享。",
            { ask = "" },
        ) {
            sharing = ask
            ask = ""
        }
}
