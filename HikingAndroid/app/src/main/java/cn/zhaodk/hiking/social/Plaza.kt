package cn.zhaodk.hiking.social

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
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.zhaodk.hiking.TrailAvatar
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.presets
import java.time.*
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.*
import org.json.JSONObject

@Composable
internal fun Plaza(nav: Navigation, id: String, state: String = "") {
    val context = androidx.compose.ui.platform.LocalContext.current
    var trail by remember { mutableStateOf<cn.zhaodk.hiking.explore.Route?>(null) }
    val seed = remember(state) { state.split(':') }
    var routeFilter by remember { mutableStateOf(seed.first()) }
    val firstDay = remember {
        seed.getOrNull(1)?.let { runCatching { LocalDate.parse(it) }.getOrNull() }
    }
    var singleDay by remember { mutableStateOf(firstDay != null) }
    var scene by remember { mutableStateOf(id.isNotBlank()) }
    var place by remember { mutableStateOf(id) }
    var places by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var selecting by remember { mutableStateOf(id.isBlank()) }
    var day by remember { mutableStateOf(firstDay ?: LocalDate.now(tripZone)) }
    var index by remember { mutableIntStateOf(0) }
    var calendar by remember { mutableStateOf(JSONObject()) }
    var editing by remember { mutableStateOf<JSONObject?>(null) }
    var target by remember { mutableStateOf<JSONObject?>(null) }
    val discover = task()
    val load = task()
    val act = task()
    suspend fun refresh() {
        if (place.isBlank()) return
        calendar =
            Api.get("hiking/outings/calendar/?destination_id=$place&day=$day&days=7&plaza=true")
    }
    LaunchedEffect(scene) {
        if (!scene && places.isEmpty()) discover.run { publicPlaces { places += it } }
    }
    LaunchedEffect(day, place) {
        index = 0
        calendar = JSONObject()
        load.run { refresh() }
    }
    val date = day.plusDays(index.toLong())
    val teams = calendar.rows("teams").filter { it.str("day") == date.toString() }
    val people =
        calendar.rows("people").filter {
            it.str("day") == date.toString() && (it.optBoolean("visible") || it.optBoolean("mine"))
        }
    val mine = people.firstOrNull { it.optBoolean("mine") }
    fun contact(person: JSONObject, invite: Boolean) =
        act.launch {
            val token = Api.post("hiking/outings/contact/", obj("id" to person.getString("id")))
            val room = Api.post(CHAT + "direct/", obj("contact_token" to token.getString("token")))
            if (invite)
                Api.post(
                    "hiking/outings/invite/",
                    obj(
                        "id" to person.getString("id"),
                        "room_id" to room.getString("room_id"),
                        "revision" to person.getInt("revision"),
                    ),
                )
            nav.room(room.getString("room_id"))
        }
    val audience =
        remember(calendar, routeFilter, singleDay, date) {
            plazaVisitors(calendar, routeFilter, date.takeIf { singleDay })
        }
    fun selectVisitor(row: JSONObject) {
        val rowDay = runCatching { LocalDate.parse(row.str("day")) }.getOrDefault(date)
        index = java.time.temporal.ChronoUnit.DAYS.between(day, rowDay).toInt().coerceIn(0, 6)
        when {
            row.has("capacity") -> nav.plan(row.getString("id"))
            Api.userId == null || Api.guest -> nav.login()
            row.optBoolean("mine") -> editing = row
            row.optBoolean("invites") -> target = row
            else -> contact(row, false)
        }
    }
    if (scene)
        Column {
            if (load.problem != null) load.Status { load.launch { refresh() } }
            act.Status()
            PlazaStage(
                Modifier.fillMaxSize(),
                audience,
                date.takeIf { singleDay },
                { next ->
                    day = next ?: LocalDate.now(tripZone)
                    index = 0
                    singleDay = next != null
                },
                full = true,
                busy = load.busy,
                back = nav::back,
                directory = { scene = false },
                initial = seed.getOrNull(2),
                openRoute = { trail = it },
                choose = ::selectVisitor,
            )
        }
    else
        Column {
            Bar("同行广场", nav::back) {
                IconButton({ scene = true }, enabled = place.isNotEmpty()) {
                    Icon(Icons.Outlined.ViewInAr, "广场场景")
                }
                IconButton({ nav.open("outings") }) { Icon(Icons.Outlined.MailOutline, "同行邀请") }
            }
            discover.Status()
            load.Status { load.launch { refresh() } }
            act.Status()
            Column(
                Modifier.weight(1f)
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 18.dp),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                Link(
                    places.firstOrNull { it.str("id") == place }?.str("name") ?: "选择目的地",
                    Icons.Outlined.Place,
                ) {
                    selecting = true
                }
                DateRow("出发日期", day.atStartOfDay(), true) { day = it.toLocalDate() }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
                    repeat(7) { i ->
                        val d = day.plusDays(i.toLong())
                        val count =
                            calendar
                                .rows("days")
                                .firstOrNull { it.str("day") == d.toString() }
                                ?.optInt("count") ?: 0
                        Column(
                            Modifier.weight(1f)
                                .clip(RoundedCornerShape(22.dp))
                                .background(if (index == i) pine else Color.Transparent)
                                .clickable { index = i }
                                .padding(vertical = 8.dp),
                            horizontalAlignment = Alignment.CenterHorizontally,
                        ) {
                            val ink =
                                if (index == i) MaterialTheme.colorScheme.onPrimary
                                else LocalContentColor.current
                            Text(
                                d.format(DateTimeFormatter.ofPattern("EEE")),
                                fontSize = 11.sp,
                                color = ink,
                            )
                            Text(d.dayOfMonth.toString(), fontWeight = FontWeight.Bold, color = ink)
                            Text("$count 人", fontSize = 11.sp, color = ink)
                        }
                    }
                }
                val casts =
                    (teams + people)
                        .filter { routeFilter.isEmpty() || it.str("route_id") == routeFilter }
                        .sortedBy { it.str("departure").ifBlank { "99" } }
                if (casts.isEmpty() && !load.busy) {
                    Landscape()
                    Text("这一天暂无同行", fontSize = 21.sp, fontWeight = FontWeight.Bold)
                }
                casts.forEach { row ->
                    val group = row.has("capacity")
                    val member = row.optBoolean("member")
                    val self = row.optBoolean("mine")
                    val label =
                        if (group)
                            row.tripName() + " · ${row.optInt("size")}/${row.optInt("capacity")}"
                        else row.str("name") + if (self) " · 我" else " · 单人"
                    val action =
                        when {
                            member -> "我的队伍"
                            row.optBoolean("pending") -> "已申请 · 查看"
                            group &&
                                (row.optInt("size") >= row.optInt("capacity") ||
                                    row.str("visibility") == "invite") -> "查看计划"
                            group -> "申请加入"
                            self -> "编辑出行"
                            row.optBoolean("invites") -> "聊聊并邀同行"
                            else -> "聊一聊"
                        }
                    Column(
                        Modifier.fillMaxWidth()
                            .clip(RoundedCornerShape(24.dp))
                            .background(
                                Brush.verticalGradient(listOf(Color(0xffe1f2ef), Color(0xfff2f1d6)))
                            )
                            .padding(16.dp)
                    ) {
                        Text(
                            label,
                            fontWeight = FontWeight.Bold,
                            fontSize = 21.sp,
                            color = Color(0xff112f24),
                        )
                        Text(
                            row.str("departure").take(5).ifBlank { "时间待定" } +
                                "  " +
                                (if (group) row.str("route_title") else row.str("route")),
                            color = Color(0xff456449),
                        )
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) {
                            repeat(if (group) row.optInt("size").coerceIn(1, 4) else 1) { i ->
                                val look =
                                    if (group) row.optJSONArray("member_looks")?.optJSONObject(i)
                                    else row.optJSONObject("look")
                                TrailAvatar(
                                    if (self || member && i == 0) null
                                    else look ?: presets[i].json(),
                                    Modifier.width(74.dp).height(126.dp),
                                )
                            }
                        }
                        if (row.str("note").isNotBlank())
                            Text(row.str("note"), color = Color(0xff112f24))
                        Primary(action, !act.busy) {
                            when {
                                group -> nav.plan(row.getString("id"))
                                Api.userId == null || Api.guest -> nav.login()
                                self -> editing = row
                                row.optBoolean("invites") -> target = row
                                else -> contact(row, false)
                            }
                        }
                    }
                }
            }
            Row(
                Modifier.fillMaxWidth().padding(12.dp),
                horizontalArrangement = Arrangement.SpaceEvenly,
            ) {
                TextButton(
                    { nav.create("new:$place:$routeFilter:$date") },
                    enabled = place.isNotBlank(),
                ) {
                    Text("发起队伍")
                }
                Primary(if (mine == null) "登记单人出行" else "编辑出行", place.isNotBlank()) {
                    if (Api.userId == null || Api.guest) nav.login() else editing = mine ?: obj()
                }
            }
        }
    trail?.let { route ->
        androidx.compose.ui.window.Dialog(
            { trail = null },
            properties =
                androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false),
        ) {
            Surface(Modifier.fillMaxSize()) {
                cn.zhaodk.hiking.explore.RouteDetail(
                    route,
                    remember { cn.zhaodk.hiking.explore.RouteStore(context) },
                    cn.zhaodk.hiking.explore.TrailActions(
                        { nav.record("", it) },
                        nav::room,
                        { value ->
                            if (value == "signin") nav.login()
                            else nav.go(startPage(false, null, value))
                        },
                        nav.login,
                    ),
                ) {
                    trail = null
                }
            }
        }
    }
    if (selecting)
        ChoiceDialog(
            "选择目的地",
            places.map { it.str("id") to it.str("name") },
            discover.busy,
            { selecting = false },
        ) {
            place = it
            routeFilter = ""
            selecting = false
        }
    target?.let { person ->
        AlertDialog(
            onDismissRequest = { target = null },
            title = { Text("邀请 ${person.str("name")} 同行？") },
            text = { Text("$date  ${person.str("destination")}") },
            confirmButton = {
                TextButton({
                    target = null
                    contact(person, true)
                }) {
                    Text("发送邀请")
                }
            },
            dismissButton = {
                Row {
                    TextButton({ target = null }) { Text("取消") }
                    TextButton({
                        target = null
                        contact(person, false)
                    }) {
                        Text("先聊聊")
                    }
                }
            },
        )
    }
    editing?.let { initial ->
        var note by remember { mutableStateOf(initial.str("note")) }
        var visible by remember { mutableStateOf(initial.optBoolean("visible")) }
        var invites by remember { mutableStateOf(initial.optBoolean("invites")) }
        var departure by remember { mutableStateOf(initial.str("departure").take(5)) }
        var route by remember { mutableStateOf(initial.str("route_id").ifBlank { routeFilter }) }
        var choosing by remember { mutableStateOf(false) }
        var cancel by remember { mutableStateOf(false) }
        val itemId = initial.str("id").ifBlank { null }
        val params = obj("id" to itemId, "revision" to initial.opt("revision"))
        AlertDialog(
            onDismissRequest = { editing = null },
            title = { Text("我的出行 · $date") },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState())) {
                    OutlinedTextField(
                        departure,
                        { departure = it.take(5) },
                        label = { Text("出发时间 HH:mm（选填）") },
                    )
                    Link(
                        calendar.rows("routes").firstOrNull { it.str("id") == route }?.str("title")
                            ?: "选择线路（选填）"
                    ) {
                        choosing = true
                    }
                    OutlinedTextField(note, { note = it.take(200) }, label = { Text("备注") })
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(visible, { visible = it })
                        Text("在广场公开")
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(invites, { invites = it }, enabled = visible)
                        Text("接受同行邀请")
                    }
                    if (itemId != null) TextButton({ cancel = true }) { Text("取消出行") }
                }
            },
            confirmButton = {
                TextButton({
                    editing = null
                    act.launch {
                        val command =
                            params
                                .put("destination_id", place)
                                .put("day", date.toString())
                                .put("note", note)
                                .put("visible", visible)
                                .put("invites", visible && invites)
                        if (departure.isNotBlank())
                            command.put("departure", LocalTime.parse(departure).toString())
                        if (route.isNotBlank()) command.put("route_id", route)
                        Api.post("hiking/outings/solo/", command)
                        refresh()
                    }
                }) {
                    Text("保存")
                }
            },
            dismissButton = { TextButton({ editing = null }) { Text("关闭") } },
        )
        if (choosing)
            ChoiceDialog(
                "选择线路",
                listOf("" to "不选线路") +
                    calendar.rows("routes").map { it.str("id") to it.str("title") },
                cancel = { choosing = false },
            ) {
                route = it
                choosing = false
            }
        if (cancel)
            Confirm("取消这次出行？", "这会使相关的未决邀请失效。", { cancel = false }) {
                editing = null
                act.launch {
                    Api.post("hiking/outings/cancel/", params)
                    refresh()
                }
            }
    }
}

@Composable
fun PlazaPreview(
    destinationId: String,
    routeVersionId: String?,
    navigate: ((String) -> Unit)? = null,
    open: () -> Unit,
) {
    if (!validId(destinationId)) return
    var selected by remember(destinationId) { mutableStateOf<LocalDate?>(null) }
    val day = selected ?: LocalDate.now(tripZone)
    var calendar by remember(destinationId, day) { mutableStateOf<JSONObject?>(null) }
    val load = task()
    suspend fun refresh() {
        calendar =
            Api.get(
                "hiking/outings/calendar/?destination_id=$destinationId&day=$day&days=7&plaza=true"
            )
    }
    LaunchedEffect(destinationId, day) { load.run { refresh() } }
    val visits =
        remember(calendar, routeVersionId, selected) {
            plazaVisitors(calendar, routeVersionId, selected)
        }
    val header = !routeVersionId.isNullOrBlank()
    fun launch(row: JSONObject? = null) {
        if (navigate != null)
            navigate(
                "plaza:$destinationId:${routeVersionId.orEmpty()}:${selected?.toString().orEmpty()}:${row?.str("id").orEmpty()}"
            )
        else open()
    }
    var directory by remember { mutableStateOf(false) }
    if (!header) {
        PlazaTimeline(
            visits,
            selected,
            { selected = it },
            load.busy,
            load.problem,
            { load.launch { refresh() } },
            { directory = true },
            {
                if (navigate == null) open()
                else if (Api.guest || Api.userId == null) navigate("signin")
                else navigate("new:$destinationId::$day")
            },
            { launch(it) },
        )
        if (directory)
            androidx.compose.ui.window.Dialog(
                { directory = false },
                properties =
                    androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false),
            ) {
                Surface(Modifier.fillMaxSize()) {
                    TimelineDirectory(visits, { directory = false }) {
                        directory = false
                        launch(it)
                    }
                }
            }
        return
    }
    Box(Modifier.fillMaxWidth().height(330.dp)) {
        PlazaStage(
            Modifier.fillMaxSize(),
            visits,
            selected,
            { selected = it },
            routeHeader = header,
            busy = load.busy,
            back = { launch() },
            choose = { launch(it) },
        )
        if (load.problem != null)
            Surface(Modifier.align(Alignment.Center), shape = RoundedCornerShape(18.dp)) {
                TextButton({ load.launch { refresh() } }) { Text("重新加载同行") }
            }
    }
}
