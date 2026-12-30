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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.explore.MapPin
import cn.zhaodk.hiking.explore.TrailMap
import java.time.*
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.*
import org.json.JSONArray
import org.json.JSONObject

@Composable
internal fun Cards(nav: Navigation, planId: String) {
    val base = CHAT + "teams/$planId/"
    val load = task()
    val edit = task()
    var data by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var room by remember { mutableStateOf<JSONObject?>(null) }
    var available by remember { mutableStateOf(false) }
    var publish by remember { mutableStateOf("") }
    var title by remember { mutableStateOf("") }
    var body by remember { mutableStateOf("") }
    var members by remember { mutableStateOf<Pair<String, List<JSONObject>>?>(null) }
    var confirm by remember { mutableStateOf<Pair<String, suspend () -> Unit>?>(null) }
    var message by remember { mutableStateOf("") }
    var meeting by remember {
        mutableStateOf(LocalDateTime.now(tripZone).plusHours(1).withSecond(0).withNano(0))
    }
    var point by remember { mutableStateOf<Pair<Double, Double>?>(null) }
    suspend fun refresh() {
        room = Api.get(base + "room/")
        data = Api.get(base + "cards/").rows("cards")
        available = true
    }
    fun ask(label: String, operation: suspend () -> Unit) {
        confirm = label to operation
    }
    LaunchedEffect(planId) { load.run { refresh() } }
    Column {
        Bar("队伍卡片", nav::back) {
            IconButton({ load.launch { refresh() } }) { Icon(Icons.Outlined.Refresh, "刷新") }
        }
        load.Status { load.launch { refresh() } }
        edit.Status()
        val current = room ?: return@Column
        if ("team_card_manage" in current.options("capabilities")) {
            Row(Modifier.horizontalScroll(rememberScrollState())) {
                listOf("notice" to "重要通知", "checklist" to "装备清单", "rally" to "集合点").forEach {
                    (key, label) ->
                    TextButton(
                        {
                            title = ""
                            body = ""
                            point = null
                            publish = key
                        },
                        enabled = key != "rally" || "team_pin" in current.options("capabilities"),
                    ) {
                        Icon(Icons.Outlined.Add, null)
                        Text(label)
                    }
                }
            }
        }
        if (message.isNotBlank()) Text(message, Modifier.padding(horizontal = 16.dp))
        if (available && data.isEmpty()) Text("暂无队伍卡片", Modifier.padding(18.dp), color = secondary)
        LazyColumn(
            contentPadding = PaddingValues(18.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            items(data, key = { it.getString("card_id") }) { card ->
                val id = card.getString("card_id")
                val path = base + "cards/$id/"
                val version = card.getInt("version")
                val payload = card.getJSONObject("payload")
                val actions = card.options("allowed_actions")
                val counts = card.getJSONObject("counts")
                val state = card.getJSONObject("my_state")
                val checked = state.options("checked_ids")
                Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(card.str("summary"), fontSize = 20.sp, fontWeight = FontWeight.Bold)
                    if (payload.str("body").isNotBlank()) Text(payload.str("body"))
                    if (payload.str("note").isNotBlank()) Text(payload.str("note"))
                    if (payload.str("meet_at").isNotBlank())
                        Text(
                            "集合时间 " +
                                payload
                                    .tripDate("meet_at")
                                    ?.format(DateTimeFormatter.ofPattern("M月d日 HH:mm"))
                        )
                    payload.optJSONObject("pin")?.optJSONObject("point")?.let { fix ->
                        TrailMap(
                            Modifier.fillMaxWidth().height(165.dp),
                            pins =
                                listOf(
                                    MapPin(
                                        id,
                                        fix.getDouble("lat") to fix.getDouble("lon"),
                                        card.str("summary"),
                                    )
                                ),
                        )
                    }
                    payload.rows("items").forEach { item ->
                        val key = item.getString("item_id")
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Checkbox(
                                key in checked,
                                { value ->
                                    edit.launch {
                                        Api.put(
                                            base + "checklists/$id/items/$key/me/",
                                            obj(
                                                "expected_version" to version,
                                                "expected_personal_revision" to
                                                    state.getInt("personal_revision"),
                                                "checked" to value,
                                            ),
                                        )
                                        refresh()
                                    }
                                },
                                enabled = "mark" in actions && !edit.busy,
                            )
                            Text(item.str("label"))
                        }
                    }
                    Text(
                        "已完成 ${counts.optInt("done")} / ${counts.optInt("total")}",
                        color = secondary,
                    )
                    Row(Modifier.horizontalScroll(rememberScrollState())) {
                        if ("ack" in actions)
                            TextButton({
                                edit.launch {
                                    Api.put(path + "ack/", obj("expected_version" to version))
                                    refresh()
                                }
                            }) {
                                Text("确认收到")
                            }
                        if ("members" in actions)
                            TextButton({
                                edit.launch {
                                    members =
                                        id to
                                            Api.get(path + "members/?version=$version")
                                                .rows("members")
                                }
                            }) {
                                Text("成员进度")
                            }
                        if ("remind" in actions)
                            TextButton({
                                ask("提醒未完成队友") {
                                    val response =
                                        Api.post(
                                            path + "reminders/",
                                            obj("expected_version" to version, "scope" to "pending"),
                                        )
                                    message = "已提醒 ${response.optInt("accepted")} 人"
                                }
                            }) {
                                Text("提醒")
                            }
                        if ("close" in actions)
                            TextButton({
                                ask("结束卡片") {
                                    Api.post(path + "close/", obj("expected_version" to version))
                                }
                            }) {
                                Text("结束")
                            }
                    }
                    if (members?.first == id)
                        members?.second?.forEach { m ->
                            Text(m.str("name") + if (m.optBoolean("done")) " · 已完成" else " · 待确认")
                        }
                    HorizontalDivider()
                }
            }
        }
        if (publish.isNotBlank())
            AlertDialog(
                onDismissRequest = { publish = "" },
                title = { Text("发布队伍卡片") },
                text = {
                    Column(Modifier.verticalScroll(rememberScrollState())) {
                        OutlinedTextField(
                            title,
                            { title = it.take(40) },
                            label = { Text(if (publish == "rally") "集合点名称" else "标题") },
                        )
                        OutlinedTextField(
                            body,
                            { body = it.take(1000) },
                            label = {
                                Text(
                                    when (publish) {
                                        "checklist" -> "每行一项装备"
                                        "rally" -> "说明"
                                        else -> "通知内容"
                                    }
                                )
                            },
                        )
                        if (publish == "rally") {
                            DateRow("集合", meeting) { meeting = it }
                            Text("点击地图选取集合点")
                            TrailMap(
                                Modifier.fillMaxWidth().height(220.dp),
                                onTap = { point = it },
                                pins = point?.let { listOf(MapPin("pin", it, title)) }.orEmpty(),
                            )
                        }
                        edit.Status()
                    }
                },
                confirmButton = {
                    TextButton(
                        {
                            edit.launch {
                                val team = current.getJSONObject("team")
                                when (publish) {
                                    "checklist" -> {
                                        val entries =
                                            body
                                                .lines()
                                                .map { it.trim() }
                                                .filter { it.isNotEmpty() }
                                                .distinct()
                                        require(
                                            entries.size in 1..50 && entries.all { it.length <= 40 }
                                        ) {
                                            "请填写 1 至 50 项装备，每项最多 40 字"
                                        }
                                        Api.post(
                                            base + "checklists/",
                                            obj(
                                                "title" to title,
                                                "member_revision" to team.getInt("member_revision"),
                                                "items" to
                                                    JSONArray(
                                                        entries.map {
                                                            obj("item_id" to uuid(), "label" to it)
                                                        }
                                                    ),
                                            ),
                                        )
                                    }
                                    "notice" ->
                                        Api.post(
                                            "hiking/plans/$planId/announcements/",
                                            obj(
                                                "title" to title,
                                                "body" to body,
                                                "require_ack" to true,
                                                "pinned" to true,
                                            ),
                                        )
                                    "rally" -> {
                                        val location = requireNotNull(point) { "请先选取集合点" }
                                        val pin =
                                            obj(
                                                "source" to "manual",
                                                "point" to
                                                    obj(
                                                        "lat" to location.first,
                                                        "lon" to location.second,
                                                    ),
                                                "label" to title,
                                                "sampled_at" to Instant.now().toString(),
                                                "route_version_id" to
                                                    team.getString("route_version_id"),
                                            )
                                        Api.post(
                                            base + "rallies/",
                                            obj(
                                                "room_id" to current.getString("room_id"),
                                                "pin" to pin,
                                                "note" to body.take(200),
                                                "meet_at" to
                                                    meeting.atZone(tripZone).toInstant().toString(),
                                                "require_ack" to true,
                                                "itinerary_revision" to
                                                    team.getInt("itinerary_revision"),
                                            ),
                                        )
                                    }
                                }
                                publish = ""
                                refresh()
                            }
                        },
                        enabled =
                            !edit.busy &&
                                title.isNotBlank() &&
                                (body.isNotBlank() || publish == "rally"),
                    ) {
                        Text("发布")
                    }
                },
                dismissButton = {
                    TextButton({ publish = "" }, enabled = !edit.busy) { Text("取消") }
                },
            )
    }
    confirm?.let { (label, operation) ->
        Confirm("$label？", "更改将同步至队伍。", { confirm = null }) {
            confirm = null
            edit.launch {
                operation()
                refresh()
            }
        }
    }
}
