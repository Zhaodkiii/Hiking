package cn.zhaodk.hiking.social

import android.app.DatePickerDialog
import android.app.TimePickerDialog
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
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
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.core.content.edit
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.explore.MapPin
import cn.zhaodk.hiking.explore.TrailMap
import java.time.*
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.*
import org.json.JSONObject

@Composable
internal fun ChoiceDialog(
    title: String,
    choices: List<Pair<String, String>>,
    loading: Boolean = false,
    cancel: () -> Unit,
    select: (String) -> Unit,
) {
    var query by remember { mutableStateOf("") }
    Dialog(cancel) {
        Surface(shape = RoundedCornerShape(24.dp)) {
            Column(Modifier.fillMaxWidth().heightIn(max = 540.dp).padding(18.dp)) {
                Bar(title, cancel)
                OutlinedTextField(
                    query,
                    { query = it },
                    Modifier.fillMaxWidth(),
                    singleLine = true,
                    placeholder = { Text("搜索") },
                )
                if (loading) LinearProgressIndicator(Modifier.fillMaxWidth())
                LazyColumn {
                    val visible = choices.filter { it.second.contains(query.trim(), true) }
                    if (visible.isEmpty() && !loading)
                        item { Text("暂无可选内容", Modifier.padding(16.dp)) }
                    items(visible) { (value, name) -> Link(name) { select(value) } }
                }
            }
        }
    }
}

@Composable
internal fun DateRow(
    label: String,
    value: LocalDateTime,
    dateOnly: Boolean = false,
    change: (LocalDateTime) -> Unit,
) {
    val context = LocalContext.current
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        if (dateOnly) {
            Icon(Icons.Outlined.CalendarMonth, null, Modifier.size(24.dp), tint = pine)
            Spacer(Modifier.width(16.dp))
        }
        Text(label, Modifier.weight(1f), fontSize = 17.sp)
        TextButton({
            DatePickerDialog(
                    context,
                    { _, year, month, day ->
                        change(
                            LocalDateTime.of(
                                LocalDate.of(year, month + 1, day),
                                value.toLocalTime(),
                            )
                        )
                    },
                    value.year,
                    value.monthValue - 1,
                    value.dayOfMonth,
                )
                .show()
        }) {
            Text(
                value.format(DateTimeFormatter.ofPattern("yyyy年M月d日")),
                Modifier.background(
                        if (dateOnly) planMoss else secondary.copy(alpha = .08f),
                        RoundedCornerShape(20.dp),
                    )
                    .padding(horizontal = 12.dp, vertical = 6.dp),
                fontSize = 16.sp,
                color = pine,
            )
        }
        if (!dateOnly)
            TextButton({
                TimePickerDialog(
                        context,
                        { _, h, m -> change(value.withHour(h).withMinute(m)) },
                        value.hour,
                        value.minute,
                        true,
                    )
                    .show()
            }) {
                Text(value.format(DateTimeFormatter.ofPattern("HH:mm")), color = pine)
            }
    }
}

internal fun teamSchedule(day: LocalDate, now: LocalDateTime): Map<String, LocalDateTime> {
    val selected = if (day < now.toLocalDate()) now.toLocalDate().plusDays(1) else day
    val start =
        maxOf(selected.atTime(8, 0), now.plusHours(1))
            .coerceAtMost(selected.plusDays(1).atStartOfDay().minusSeconds(1))
    val lead = (Duration.between(now, start).seconds / 2).coerceIn(0, 1800)
    val meet = start.minusSeconds(lead)
    return mapOf(
        "starts_at" to start,
        "meet_at" to meet,
        "signup_ends_at" to meet,
        "ends_eta" to start.plusHours(6),
    )
}

@Composable
internal fun PlanEditor(nav: Navigation, page: Page) {
    val editing = page.kind == "edit"
    val seed = page.id.split(':')
    val prefs =
        LocalContext.current.getSharedPreferences("plan-drafts-" + Api.baseUrl.hashCode(), 0)
    val key = "${Api.userId}/${page.id}"
    val draft = remember { runCatching { JSONObject(prefs.getString(key, "")!!) }.getOrNull() }
    val load = task()
    val placeLoad = task()
    val routeLoad = task()
    val save = task()
    var ready by remember { mutableStateOf(false) }
    var plan by remember { mutableStateOf<JSONObject?>(null) }
    var preview by remember { mutableStateOf(false) }
    var more by remember { mutableStateOf(editing) }
    var picker by remember { mutableStateOf("") }
    var places by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var routes by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var placeId by remember { mutableStateOf(seed.getOrNull(1).orEmpty()) }
    var routeVersion by remember { mutableStateOf(seed.getOrNull(2).orEmpty()) }
    var scope by remember { mutableStateOf("public") }
    var zone by remember { mutableStateOf(tripZone) }
    val dates = remember {
        val now = LocalDateTime.now(tripZone).withNano(0)
        val day =
            seed.getOrNull(3)?.let { runCatching { LocalDate.parse(it) }.getOrNull() }
                ?: now.toLocalDate().plusDays(1)
        mutableStateMapOf<String, LocalDateTime>().apply { putAll(teamSchedule(day, now)) }
    }
    val times =
        mapOf(
            "meet_at" to "集合",
            "starts_at" to "出发",
            "ends_eta" to "预计结束",
            "signup_ends_at" to "报名截止",
        )
    val fields = remember {
        mutableStateMapOf("min_people" to "2", "max_people" to "6", "currency" to "CNY")
    }
    val names =
        linkedMapOf(
            "title" to "队伍名称（自动生成）",
            "intro" to "行程简介",
            "public_meet_area" to "公开集合区域",
            "requirements" to "参与要求",
            "equipment" to "装备建议",
            "transport_note" to "交通安排",
            "cancellation_note" to "取消说明",
        )
    val meeting =
        linkedMapOf("address" to "集合点地址", "instructions" to "集合说明", "emergency_guidance" to "应急说明")
    var point by remember { mutableStateOf<Pair<Double, Double>?>(null) }
    var client by remember {
        mutableStateOf(draft?.str("client_uuid")?.takeIf { it.isNotBlank() } ?: uuid())
    }
    val place = places.firstOrNull { it.str("id") == placeId }
    val route = routes.firstOrNull { it.str("version_id") == routeVersion }
    val placeName =
        place?.str("name")
            ?: plan
                ?.takeIf { it.str("destination_id") == placeId }
                ?.str("destination_name")
                .orEmpty()
    val routeName =
        route?.str("title")
            ?: plan
                ?.takeIf { it.str("route_version_id") == routeVersion }
                ?.str("route_title")
                .orEmpty()
    val title =
        fields["title"].orEmpty().trim().ifBlank {
            if (placeName.isBlank()) "" else "${placeName.take(56)}徒步计划"
        }
    val schedule = dates.mapValues { it.value.atZone(zone).toInstant() }
    val isDraft = plan == null || plan?.str("lifecycle") == "draft"
    fun payload(): JSONObject {
        val payload =
            obj(
                "client_uuid" to client,
                "visibility" to scope,
                "timezone" to zone.id,
                "destination_id" to (placeId.ifBlank { null } ?: JSONObject.NULL),
                "route_version_id" to (routeVersion.ifBlank { null } ?: JSONObject.NULL),
            )
        fields.forEach { (k, v) ->
            when (k) {
                "min_people",
                "max_people" -> payload.put(k, v.toIntOrNull() ?: 0)
                "cost_low_minor",
                "cost_high_minor" ->
                    payload.put(
                        k,
                        v.toBigDecimalOrNull()?.movePointRight(2)?.toInt() ?: JSONObject.NULL,
                    )
                in names,
                "currency",
                "change_reason" -> payload.put(k, v)
            }
        }
        schedule.forEach { (k, v) -> payload.put(k, v.toString()) }
        if (scope == "private")
            payload.put("min_people", 1).put("max_people", 1).put("signup_ends_at", JSONObject.NULL)
        payload.put(
            "meeting",
            obj(
                    "lon" to (point?.second ?: JSONObject.NULL),
                    "lat" to (point?.first ?: JSONObject.NULL),
                )
                .apply { meeting.keys.forEach { put(it, fields[it].orEmpty()) } },
        )
        return payload
    }
    suspend fun bootstrap() {
        if (editing) plan = Api.get("hiking/plans/${page.id}/")
        val data =
            draft?.takeIf { !editing || it.optInt("revision") == plan?.optInt("revision") } ?: plan
        if (data != null) {
            placeId = data.str("destination_id")
            routeVersion = data.str("route_version_id")
            scope = data.str("visibility").ifBlank { "public" }
            zone = runCatching { ZoneId.of(data.str("timezone")) }.getOrDefault(tripZone)
            times.keys.forEach { k -> data.tripDate(k)?.let { dates[k] = it.toLocalDateTime() } }
            (names.keys + listOf("currency", "min_people", "max_people", "change_reason"))
                .forEach { k -> if (!data.isNull(k)) fields[k] = data.str(k) }
            listOf("cost_low_minor", "cost_high_minor").forEach { k ->
                if (!data.isNull(k)) fields[k] = (data.getInt(k) / 100.0).toString()
            }
            data.optJSONObject("meeting")?.let { m ->
                meeting.keys.forEach { fields[it] = m.str(it) }
                if (!m.isNull("lat") && !m.isNull("lon"))
                    point = m.getDouble("lat") to m.getDouble("lon")
            }
        }
        ready = true
    }
    LaunchedEffect(Unit) { load.run { bootstrap() } }
    LaunchedEffect(Unit) { placeLoad.run { publicPlaces { places += it } } }
    LaunchedEffect(placeId, ready) {
        if (placeId.isNotBlank() && ready)
            routeLoad.run {
                routes = emptyList()
                var cursor = ""
                val seen = mutableSetOf<String>()
                do {
                    val next =
                        Api.get(
                            "hiking/destinations/$placeId/routes/?purpose=planning" +
                                if (cursor != "") "&cursor=" + android.net.Uri.encode(cursor)
                                else ""
                        )
                    routes += next.rows()
                    cursor = next.str("next_cursor")
                } while (cursor.isNotBlank() && seen.add(cursor))
            }
    }
    if (ready) {
        val encoded = payload().put("revision", plan?.optInt("revision")).toString()
        LaunchedEffect(encoded) { prefs.edit { putString(key, encoded) } }
    }
    fun savePlan(publish: Boolean) =
        save.launch {
            val data = payload().put("title", title)
            val original = plan
            val min = data.getInt("min_people")
            require(min in 1..1000 && data.getInt("max_people") in min..1000) { "请检查成行人数" }
            if (publish || !isDraft) {
                require(title.length >= 4 && placeId.isNotBlank()) { "请选择目的地，队伍名称至少四个字" }
                require(
                    schedule.getValue("meet_at") <= schedule.getValue("starts_at") &&
                        schedule.getValue("starts_at") < schedule.getValue("ends_eta")
                ) {
                    "请核对集合、出发和结束时间"
                }
                if (scope != "private")
                    require(schedule.getValue("signup_ends_at") <= schedule.getValue("meet_at")) {
                        "报名截止应早于集合"
                    }
            }
            val saved =
                if (original == null) Api.post("hiking/plans/", data, client)
                else {
                    data.remove("client_uuid")
                    Api.patch(
                        "hiking/plans/${original.getString("id")}/",
                        data.put("revision", original.getInt("revision")),
                    )
                }
            plan = saved
            val id = saved.getString("id")
            if (publish && saved.str("lifecycle") == "draft")
                Api.post(
                    "hiking/plans/$id/publish/",
                    obj("revision" to saved.getInt("revision"), "visibility" to scope),
                )
            prefs.edit { remove(key) }
            val destination =
                if (!editing && publish && scope == "invite") Page("live", id, "invite")
                else Page("plan", id)
            if (nav.stack.size > 1) {
                nav.stack.removeAt(nav.stack.lastIndex)
                nav.go(destination)
            } else nav.stack[0] = destination
        }
    val quick = !editing && scope != "private"
    var pickScope by remember { mutableStateOf(false) }
    val options = mapOf("public" to "公开招募", "invite" to "仅邀请", "private" to "仅自己可见")
    LaunchedEffect(save.problem) { if (save.problem != null) more = true }
    Column(
        Modifier.fillMaxSize()
            .background(if (quick) Color.Black.copy(alpha = .19f) else Color.Transparent)
            .padding(top = if (quick) 15.dp else 0.dp)
            .clip(
                RoundedCornerShape(
                    topStart = if (quick) 36.dp else 0.dp,
                    topEnd = if (quick) 36.dp else 0.dp,
                )
            )
            .background(planPaper)
            .imePadding()
    ) {
        if (quick)
            Bar(
                "发起队伍",
                leading = {
                    IconButton(
                        { if (!save.busy) nav.back() },
                        Modifier.padding(start = 6.dp)
                            .size(44.dp)
                            .border(.7.dp, secondary.copy(alpha = .2f), RoundedCornerShape(22.dp)),
                    ) {
                        Icon(Icons.Outlined.Close, "关闭", tint = planInk)
                    }
                },
            )
        else
            Bar(
                if (editing) "编辑计划" else if (scope == "private") "发起计划" else "发起队伍",
                { if (preview) preview = false else if (!save.busy) nav.back() },
            ) {
                if (isDraft)
                    TextButton({ savePlan(false) }, enabled = ready && !save.busy) { Text("存草稿") }
            }
        load.Status { load.launch { bootstrap() } }
        save.Status()
        if (!ready) return@Column
        Column(
            Modifier.weight(1f)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = if (quick) 16.dp else 20.dp, vertical = 10.dp)
                .animateContentSize(),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Box(
                Modifier.width(200.dp)
                    .align(Alignment.CenterHorizontally)
                    .padding(top = if (quick) 39.dp else 0.dp, bottom = if (quick) 30.dp else 0.dp)
            ) {
                Landscape()
            }
            if (!quick)
                Text(
                    if (preview) "发布预览" else "行程安排",
                    fontSize = 28.sp,
                    fontWeight = FontWeight.Bold,
                )
            if (preview) {
                Text(title, fontSize = 22.sp, fontWeight = FontWeight.Bold)
                Text(
                    listOf(placeName, routeName, options[scope].orEmpty())
                        .filter { it.isNotBlank() }
                        .joinToString(" · ")
                )
                times.forEach { (k, v) ->
                    if (scope != "private" || k != "signup_ends_at")
                        Text("$v   ${dates[k]?.format(DateTimeFormatter.ofPattern("M月d日 HH:mm"))}")
                }
                Text("${fields["min_people"]} – ${fields["max_people"]} 人（含发起人）")
                names
                    .filterKeys { it != "title" }
                    .forEach { (k, v) -> if (!fields[k].isNullOrBlank()) Text("$v  ${fields[k]}") }
                Text("详细集合点只对有权限的队友可见", color = secondary)
            } else {
                if (quick) {
                    Column(
                        Modifier.fillMaxWidth()
                            .clip(RoundedCornerShape(26.dp))
                            .background(planSurface)
                    ) {
                        Row(
                            Modifier.fillMaxWidth()
                                .heightIn(min = 79.dp)
                                .clickable { picker = "place" }
                                .padding(start = 29.dp, end = 13.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(26.dp),
                        ) {
                            Icon(
                                if (placeName.isBlank()) Icons.Outlined.Place
                                else Icons.Outlined.Landscape,
                                null,
                                Modifier.size(44.dp)
                                    .background(planMoss, RoundedCornerShape(12.dp))
                                    .padding(10.dp),
                                tint = planInk,
                            )
                            Column(Modifier.weight(1f)) {
                                if (placeName.isNotBlank())
                                    Text("目的地", fontSize = 13.sp, color = secondary)
                                Text(
                                    placeName.ifBlank { "选择目的地" },
                                    fontSize = 17.sp,
                                    color = planInk,
                                    fontWeight = FontWeight.SemiBold,
                                )
                            }
                            Icon(
                                Icons.Outlined.ChevronRight,
                                null,
                                tint = planInk.copy(alpha = .72f),
                            )
                        }
                        HorizontalDivider(
                            Modifier.padding(start = 100.dp, end = 20.dp),
                            color = secondary.copy(alpha = .13f),
                        )
                        Box(
                            Modifier.heightIn(min = 63.dp).padding(start = 20.dp, end = 8.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            DateRow("出发日期", dates.getValue("starts_at"), true) { d ->
                                dates.putAll(
                                    teamSchedule(
                                        d.toLocalDate(),
                                        LocalDateTime.now(zone).withNano(0),
                                    )
                                )
                            }
                        }
                    }
                } else
                    Link("目的地", Icons.Outlined.Place, placeName.ifBlank { "选择目的地" }) {
                        picker = "place"
                    }
                placeLoad.Status {
                    placeLoad.launch {
                        places = emptyList()
                        publicPlaces { places += it }
                    }
                }
                if (!quick)
                    Row(
                        Modifier.horizontalScroll(rememberScrollState()),
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        options.forEach { (k, v) ->
                            if (isDraft || (scope == "private") == (k == "private"))
                                FilterChip(scope == k, { scope = k }, { Text(v) })
                        }
                    }
                if (!quick)
                    DateRow("出发日期", dates.getValue("starts_at"), true) { d ->
                        val delta = java.time.Duration.between(dates.getValue("starts_at"), d)
                        dates.keys.toList().forEach { dates[it] = dates.getValue(it).plus(delta) }
                    }
                val clock = DateTimeFormatter.ofPattern("H:mm")
                Text(
                    "${dates["meet_at"]?.format(clock)} 集合 · ${dates["starts_at"]?.format(clock)} 出发 · 最多 ${fields["max_people"]} 人",
                    modifier = Modifier.padding(start = if (quick) 20.dp else 0.dp),
                    color = secondary.copy(alpha = .7f),
                    fontSize = 13.sp,
                    lineHeight = 16.sp,
                )
                Row(
                    Modifier.fillMaxWidth()
                        .padding(top = 8.dp)
                        .clip(RoundedCornerShape(26.dp))
                        .background(planSurface)
                        .clickable { more = !more }
                        .heightIn(min = 52.dp)
                        .padding(horizontal = 20.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(if (quick) "补充信息（选填）" else "更多设置", Modifier.weight(1f), fontSize = 17.sp)
                    Icon(if (more) Icons.Outlined.ExpandMore else Icons.Outlined.ChevronRight, null)
                }
                if (more) {
                    Link("徒步线路（选填）", Icons.Outlined.Route, routeName.ifBlank { "选择线路" }) {
                        picker = if (placeId.isBlank()) "place" else "route"
                    }
                    routeLoad.Status()
                    if (quick && isDraft)
                        TextButton({ savePlan(false) }, enabled = !save.busy) { Text("存草稿") }
                    names.forEach { (k, label) -> Field(fields, k, label) }
                    times.forEach { (k, v) ->
                        if (scope != "private" || k != "signup_ends_at")
                            DateRow(v, dates.getValue(k)) { dates[k] = it }
                    }
                    Link("当地时区", caption = zone.id) { picker = "zone" }
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Field(fields, "min_people", "成行人数", Modifier.weight(1f), true)
                        Field(fields, "max_people", "人数上限", Modifier.weight(1f), true)
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Field(fields, "cost_low_minor", "费用下限", Modifier.weight(1f), true)
                        Field(fields, "cost_high_minor", "费用上限", Modifier.weight(1f), true)
                        Field(fields, "currency", "币种", Modifier.weight(.7f))
                    }
                    Text("详细集合点（仅队员可见）", fontWeight = FontWeight.SemiBold)
                    val seedPoint =
                        place
                            ?.let { it.optDouble("center_lat") to it.optDouble("center_lon") }
                            ?.takeIf { it.first.isFinite() && it.second.isFinite() }
                    val pins = (point ?: seedPoint)?.let { listOf(MapPin("meeting", it)) }.orEmpty()
                    TrailMap(
                        Modifier.fillMaxWidth().height(180.dp),
                        pins = pins,
                        onTap = { point = it },
                    )
                    TextButton({ point = null }, enabled = point != null) {
                        Text(if (point == null) "点按地图选择集合位置" else "清除集合位置")
                    }
                    meeting.forEach { (k, v) -> Field(fields, k, v) }
                    if (!isDraft) Field(fields, "change_reason", "变更说明")
                }
            }
        }
        if (quick)
            Row(
                Modifier.fillMaxWidth().background(planSurface).padding(16.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Box {
                    TextButton({ pickScope = true }) {
                        Text(options[scope].orEmpty(), fontSize = 17.sp, color = pine)
                        Icon(Icons.Outlined.UnfoldMore, "可见范围", Modifier.size(16.dp), tint = pine)
                    }
                    DropdownMenu(pickScope, { pickScope = false }) {
                        options.forEach { (value, label) ->
                            DropdownMenuItem(
                                { Text(label) },
                                {
                                    scope = value
                                    pickScope = false
                                },
                            )
                        }
                    }
                }
                Button(
                    { if (placeId.isBlank()) picker = "place" else savePlan(true) },
                    Modifier.weight(1f).heightIn(min = 44.dp),
                    enabled = !save.busy,
                    colors =
                        ButtonDefaults.buttonColors(
                            containerColor = if (isSystemInDarkTheme()) pine else Color(0xff1c3d30)
                        ),
                ) {
                    Text("发布队伍", fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                }
            }
        else
            Row(
                Modifier.fillMaxWidth().padding(14.dp),
                horizontalArrangement = Arrangement.Center,
            ) {
                Primary(if (!preview) "预览计划" else if (isDraft) "确认发布" else "保存修改", !save.busy) {
                    if (preview) savePlan(isDraft) else preview = true
                }
            }
    }
    when (picker) {
        "place" ->
            ChoiceDialog(
                "选择目的地",
                places.map { it.str("id") to it.str("name") },
                placeLoad.busy,
                { picker = "" },
            ) {
                if (placeId != it) {
                    placeId = it
                    routeVersion = ""
                    point = null
                }
                picker = ""
            }
        "route" ->
            ChoiceDialog(
                "选择线路",
                listOf("" to "不选线路") + routes.map { it.str("version_id") to it.str("title") },
                routeLoad.busy,
                { picker = "" },
            ) {
                routeVersion = it
                picker = ""
            }
        "zone" ->
            ChoiceDialog(
                "当地时区",
                ZoneId.getAvailableZoneIds().sorted().map { it to it },
                cancel = { picker = "" },
            ) {
                zone = ZoneId.of(it)
                picker = ""
            }
    }
}

@Composable
private fun Field(
    fields: MutableMap<String, String>,
    key: String,
    title: String,
    modifier: Modifier = Modifier,
    numeric: Boolean = false,
) {
    OutlinedTextField(
        fields[key].orEmpty(),
        { fields[key] = it.take(1000) },
        modifier.fillMaxWidth(),
        label = { Text(title) },
        keyboardOptions =
            KeyboardOptions(keyboardType = if (numeric) KeyboardType.Decimal else KeyboardType.Text),
    )
}
