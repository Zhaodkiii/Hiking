package cn.zhaodk.hiking.social

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import cn.zhaodk.hiking.core.AccountScope
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.explore.LatLon
import cn.zhaodk.hiking.explore.coords
import cn.zhaodk.hiking.explore.valid
import cn.zhaodk.hiking.recording.Fix
import cn.zhaodk.hiking.recording.Recorder
import java.time.Duration
import java.time.Instant
import java.util.Locale
import kotlin.math.roundToInt
import kotlinx.coroutines.*
import org.json.JSONObject

internal fun teamCenter(value: String): LatLon? {
    val parts = value.split(',')
    if (parts.size != 2) return null
    val lat = parts.first().toDoubleOrNull() ?: return null
    val lon = parts.last().toDoubleOrNull() ?: return null
    return (lat to lon).takeIf { it.valid() }
}

internal fun nearbyPath(center: LatLon): String {
    require(center.valid())
    // Discovery needs only the rounded map center. Never send a raw GPS sample.
    fun coarse(v: Double) = String.format(Locale.ROOT, "%.2f", v).toDouble()
    return CHAT + "plan-live/nearby/?lat=${coarse(center.first)}&lon=${coarse(center.second)}"
}

internal fun visibleNearbyTeam(row: JSONObject, now: Instant): Boolean {
    val sample = instant(row.str("sampled_at")) ?: return false
    val expiry = instant(row.str("expires_at")) ?: return false
    return validId(row.str("plan_id")) && row.coords() != null && expiry > now &&
        sample <= now.plusSeconds(10) && sample > now.minusSeconds(1800)
}

internal suspend fun nearbyTeams(center: LatLon): List<JSONObject> {
    val owner = Api.userId?.takeUnless { Api.guest } ?: return emptyList()
    if (!center.valid()) return emptyList()
    val page = withContext(AccountScope(owner)) { Api.get(nearbyPath(center)) }
    val now = Instant.now()
    return page.rows().filter { visibleNearbyTeam(it, now) }
}

private suspend fun teamRoomId(plan: String): String {
    require(validId(plan))
    val value = Api.get(CHAT + "plan-live/$plan/")
    check(value.str("plan_id") == plan && validId(value.str("room_id"))) { "队伍已更新，请重试" }
    return value.getString("room_id")
}

internal suspend fun Navigation.enterTeam(plan: String) {
    val room = teamRoomId(plan)
    currentCoroutineContext().ensureActive()
    go(Page("positions", room))
}

internal fun nearbyCommand(plan: String, action: String): JSONObject {
    require(validId(plan) && action in setOf("apply", "status", "withdraw"))
    return obj("plan_id" to plan, "action" to action, "via_map" to true)
}

@Composable
internal fun NearbyTeamCard(team: JSONObject, enterRoom: (String) -> Unit) {
    val plan = team.str("plan_id")
    val owner = Api.userId ?: return
    var status by remember(plan, owner) { mutableStateOf<String?>(null) }
    val pending = status == "pending" || (status == null && team.optBoolean("pending"))
    val full = team.optInt("count") >= team.optInt("max_people")
    val task = task()
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var now by remember { mutableStateOf(Instant.now()) }
    fun request(action: String) = task.launch {
        status = Api.post(CHAT + "plan-live/join/", nearbyCommand(plan, action)).getString("status")
    }
    LaunchedEffect(plan, pending, lifecycle) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (isActive) {
                now = Instant.now()
                delay(if (pending) 4000 else 15000)
                if (pending && !task.busy) request("status")
            }
        }
    }
    val snapshot by Recorder.state.collectAsState()
    val fix = snapshot.takeIf { it.owner == owner }?.current
    val distance = fix?.takeIf { now.toEpochMilli() - it.time in -2000L..30000L && it.accuracy <= 100 }
        ?.let { here -> team.coords()?.let { here.meters(Fix(it.first, it.second, 0)) } }
    val source = if (team.str("location_source") == "member") "队员大致位置" else "队长大致位置"
    val age = instant(team.str("sampled_at"))?.let { Duration.between(it, now).toMinutes() }
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Icon(Icons.Outlined.Groups, null, tint = Color(0xff5856d6))
            Text(team.tripName(), Modifier.weight(1f), fontSize = 20.sp, fontWeight = FontWeight.Bold)
            Text("${team.optInt("count")}/${team.optInt("max_people")} 人")
        }
        Text("队长 · " + team.str("leader_name"))
        team.str("route_title").takeIf { it.isNotBlank() }?.let { Text(it) }
        Text(if (distance == null) source else "约 ${(distance / 100).roundToInt().coerceAtLeast(1) * 100} 米 · $source", color = secondary)
        if (age != null && age >= 2) Text("$age 分钟前更新", color = secondary)
        Text("入队后可查看队友共享的位置。你的位置默认不共享。", fontSize = 13.sp, color = secondary)
        task.Status()
        when {
            status == "member" -> {
                Text("已加入队伍")
                Primary("进入队伍", !task.busy) { task.launch { enterRoom(teamRoomId(plan)) } }
            }
            pending -> {
                Text("已申请，等待队长同意", fontWeight = FontWeight.SemiBold)
                OutlinedButton({ request("withdraw") }, enabled = !task.busy) { Text("撤回申请") }
            }
            !visibleNearbyTeam(team, now) -> Text("队伍已移出附近地图", color = secondary)
            else -> {
                if (status == "rejected") Text("队长未通过本次申请", color = secondary)
                Button({ request("apply") }, Modifier.fillMaxWidth(), enabled = !full && !task.busy,
                    colors = ButtonDefaults.buttonColors(containerColor = pine)) {
                    Text(if (full) "队伍已满" else "申请加入")
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun TeamEntrance(nav: Navigation, center: LatLon?) {
    var nearby by rememberSaveable { mutableStateOf(false) }
    var scanner by remember { mutableStateOf(false) }
    var inspect by remember { mutableStateOf<JSONObject?>(null) }
    var plans by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var discovered by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var discover by rememberSaveable { mutableStateOf(true) }
    val load = task()
    val enter = task()
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    suspend fun refresh() {
        if (nearby) discovered = if (center != null && discover) nearbyTeams(center) else emptyList()
        else plans = Api.get(CHAT + "plan-live/").rows().filter { validId(it.str("room_id")) }
    }
    LaunchedEffect(nearby, discover, lifecycle) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            do {
                load.run { refresh() }
                if (!nearby || !discover || center == null) break
                delay(12000)
            } while (isActive)
        }
    }
    fun open(room: String) {
        // Joining from a browsing map must not bind, switch or stop the recorder.
        while (nav.stack.size > 1) nav.stack.removeAt(nav.stack.lastIndex)
        nav.stack[0] = Page("positions", room)
    }
    if (scanner) TeamScanner({ scanner = false }) {
        scanner = false
        nav.go(Page("join", it))
    }
    ModalBottomSheet(onDismissRequest = nav::back) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp).navigationBarsPadding(),
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("加入队伍", Modifier.weight(1f), fontSize = 22.sp, fontWeight = FontWeight.Bold)
                IconButton(nav::back) { Icon(Icons.Outlined.Close, "关闭") }
            }
            Row(Modifier.fillMaxWidth().clip(CircleShape).background(secondary.copy(.1f)).padding(3.dp)) {
                listOf("我的计划", "附近队伍").forEachIndexed { index, label ->
                    val selected = nearby == (index == 1)
                    Surface(Modifier.weight(1f).clip(CircleShape).clickable { nearby = index == 1 },
                        shape = CircleShape, color = if (selected) MaterialTheme.colorScheme.surface else Color.Transparent) {
                        Box(Modifier.height(32.dp), contentAlignment = Alignment.Center) {
                            Text(label, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                        }
                    }
                }
            }
            load.Status { load.launch { refresh() } }
            enter.Status()
            LazyColumn(Modifier.heightIn(min = 190.dp, max = 380.dp)) {
                if (nearby) item {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text("发现附近队伍", Modifier.weight(1f))
                        Switch(discover, { discover = it })
                    }
                }
                val entries = if (nearby) discovered else plans
                if (!load.busy && entries.isEmpty() && (!nearby || discover))
                    item {
                        Text(when {
                            !nearby -> "暂无进行中的计划\n扫码加入，或发起自己的队伍。"
                            center == null -> "等待定位或放大地图"
                            else -> "地图中心附近暂无可加入的队伍"
                        }, Modifier.fillMaxWidth().padding(vertical = 30.dp), color = secondary,
                            textAlign = androidx.compose.ui.text.style.TextAlign.Center)
                    }
                items(entries) { team ->
                    val count = if (nearby) team.optInt("count") else team.rows("members").size
                    val people = "$count/${team.optInt("max_people")} 人"
                    val title = if (nearby) team.str("leader_name") else
                        listOf(team.str("day"), team.str("departure").take(5)).filter { it.isNotBlank() }.joinToString(" ")
                    val requests = team.rows("requests").size
                    val summary = listOf(title, people, if (requests > 0) "$requests 条申请" else "")
                        .filter { it.isNotBlank() }.joinToString(" · ")
                    Row(Modifier.fillMaxWidth().clickable(enabled = !enter.busy) {
                        if (nearby) inspect = team
                        else enter.launch { open(teamRoomId(team.getString("plan_id"))) }
                    }.padding(vertical = 14.dp), verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Portrait(team.tripName(), type = "team", size = 44)
                        Column(Modifier.weight(1f)) {
                            Text(team.tripName(), fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(summary, fontSize = 13.sp, color = secondary, maxLines = 2)
                        }
                        Text(if (!nearby) "进入" else if (team.optBoolean("pending")) "已申请" else "查看", color = pine)
                    }
                    HorizontalDivider(Modifier.padding(start = 56.dp), color = secondary.copy(.16f))
                }
            }
            Row(Modifier.fillMaxWidth().padding(bottom = 12.dp).background(pine.copy(.06f), RoundedCornerShape(16.dp)),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.SpaceEvenly) {
                TextButton({ scanner = true }) { Icon(Icons.Outlined.QrCodeScanner, null); Text("扫码") }
                VerticalDivider(Modifier.height(19.dp))
                TextButton({ nav.go(Page("join")) }) { Text("#  队伍码") }
                VerticalDivider(Modifier.height(19.dp))
                TextButton({ nav.create() }) { Icon(Icons.Outlined.Add, null); Text("发起队伍") }
            }
        }
    }
    inspect?.let { selected ->
        ModalBottomSheet(onDismissRequest = { inspect = null }) {
            Column(Modifier.padding(horizontal = 20.dp).padding(bottom = 24.dp)) {
                NearbyTeamCard(discovered.firstOrNull { it.str("plan_id") == selected.str("plan_id") } ?: selected, ::open)
            }
        }
    }
}
