package cn.zhaodk.hiking.social

import android.net.Uri
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.zhaodk.hiking.R
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.tr
import cn.zhaodk.hiking.explore.Route
import cn.zhaodk.hiking.explore.RouteStore
import cn.zhaodk.hiking.explore.TrailMap
import coil.compose.AsyncImage
import java.time.*
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.*
import org.json.JSONObject

internal val tripZone: ZoneId = ZoneId.of("Asia/Shanghai")
private val datePattern = DateTimeFormatter.ofPattern("M月d日 E HH:mm")

internal fun JSONObject.tripDate(field: String) =
    instant(str(field))
        ?.atZone(runCatching { ZoneId.of(getString("timezone")) }.getOrDefault(tripZone))

internal fun JSONObject.tripName() =
    str("title").ifBlank { str("destination_name").ifBlank { "徒步计划" } }

internal fun activeCreated(plan: JSONObject, now: Instant): Boolean =
    plan.str("role") == "organizer" &&
        plan.str("visibility") in setOf("public", "invite") &&
        when (plan.str("lifecycle")) {
            "scheduled" -> instant(plan.str("meet_at"))?.isAfter(now) == true
            "confirmed" -> instant(plan.str("ends_eta"))?.isAfter(now) != false
            else -> false
        }

suspend fun hasCreatedTeams(): Boolean {
    if (Api.userId == null || Api.guest) return false
    var cursor = ""
    val seen = hashSetOf<String>()
    do {
        val page =
            Api.get(
                "hiking/me/plans/?view=home&scope=created_teams&limit=50" +
                    if (cursor.isBlank()) "" else "&cursor=" + Uri.encode(cursor)
            )
        if (page.rows().any { activeCreated(it, Instant.now()) }) return true
        cursor = page.str("next_cursor")
    } while (cursor.isNotBlank() && seen.add(cursor))
    return false
}

internal fun upcoming(plans: List<JSONObject>, now: Instant) =
    plans
        .filter {
            it.str("visibility") != "private" &&
                it.str("lifecycle") in setOf("scheduled", "confirmed") &&
                instant(it.str("ends_eta"))?.isAfter(now) != false &&
                (it.str("role") == "organizer" ||
                    it.str("application_status") in setOf("accepted", "pending", "reconfirm"))
        }
        .sortedWith(
            compareBy<JSONObject> {
                    when {
                        it.str("application_status") == "pending" -> 3
                        it.str("application_status") == "reconfirm" ||
                            it.str("home_attention") == "route_unavailable" -> 1
                        else -> 2
                    }
                }
                .thenBy {
                    instant(it.str("meet_at")) ?: instant(it.str("starts_at")) ?: Instant.MAX
                }
        )

internal fun discoverTimes(weekend: Boolean, now: Instant): Pair<Instant, Instant?> {
    if (!weekend) return now to null
    val day = now.atZone(tripZone).toLocalDate()
    val monday = day.minusDays(day.dayOfWeek.value.toLong() - 1).atStartOfDay(tripZone)
    return maxOf(now, monday.plusDays(5).toInstant()) to monday.plusDays(7).toInstant()
}

@Composable
internal fun Landscape(people: Int = 0) {
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        Image(
            painterResource(R.drawable.team_mountain),
            null,
            Modifier.fillMaxWidth(),
            contentScale = ContentScale.FillWidth,
        )
        val path =
            listOf(
                .204f to .672f,
                .306f to .624f,
                .368f to .569f,
                .453f to .535f,
                .466f to .438f,
                .571f to .397f,
                .633f to .325f,
                .715f to .205f,
            )
        val side = maxWidth * .052f
        BoxWithConstraints(Modifier.matchParentSize()) {
            path.take(people.coerceAtLeast(0)).forEach { (x, y) ->
                Icon(
                    Icons.Outlined.Hiking,
                    null,
                    Modifier.offset(maxWidth * x - side / 2, maxHeight * y - side).size(side),
                    tint = Color(0xff0f4236),
                )
            }
        }
    }
}

private fun subtitle(plan: JSONObject): String {
    val date = plan.tripDate("starts_at")?.format(datePattern).orEmpty()
    val status =
        when {
            plan.str("lifecycle") == "draft" -> "草稿"
            plan.str("lifecycle") == "cancelled" -> "已取消"
            plan.str("lifecycle") == "completed" -> "已完成"
            plan.str("application_status") == "pending" -> "待审核"
            plan.str("application_status") == "reconfirm" -> "待确认"
            plan.str("home_attention") == "route_unavailable" -> "线路变更"
            plan.str("application_status") == "accepted" -> "已加入"
            plan.str("role") == "organizer" -> "我发起的"
            else -> "余 ${plan.optInt("seats_remaining")} 位"
        }
    return listOf(date, status).filter { it.isNotBlank() }.joinToString("  ·  ")
}

@Composable
internal fun TeamHome(nav: Navigation) {
    val load = task()
    var plans by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var suggestions by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var selected by remember { mutableStateOf("") }
    var weekend by remember { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    var live by remember { mutableStateOf<JSONObject?>(null) }
    suspend fun fetch() {
        plans =
            if (Api.userId != null)
                upcoming(
                    Api.get("hiking/me/plans/?view=home&scope=all&limit=12").rows(),
                    Instant.now(),
                )
            else emptyList()
        if (plans.isEmpty()) {
            val (start, end) = discoverTimes(weekend, Instant.now())
            suggestions =
                Api.get(
                        "hiking/plans/?limit=5&seats_available=true&from=$start" +
                            (end?.let { "&to=$it" } ?: "")
                    )
                    .rows()
        }
    }
    LaunchedEffect(weekend) { load.run { fetch() } }
    val main = plans.firstOrNull { it.str("id") == selected } ?: plans.firstOrNull()
    val id = main?.str("id")
    LaunchedEffect(id) {
        live = null
        if (id != null && main.str("application_status") != "pending")
            live =
                try {
                    Api.get(CHAT + "plan-live/$id/")
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    null
                }
    }
    Column(
        Modifier.fillMaxWidth()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 22.dp)
            .padding(top = 26.dp, bottom = 16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                tr("队伍", "Teams"),
                Modifier.weight(1f),
                fontWeight = FontWeight.Bold,
                fontSize = 34.sp,
            )
            IconButton(
                { nav.create() },
                Modifier.size(46.dp)
                    .border(
                        .7.dp,
                        secondary.copy(alpha = .2f),
                        androidx.compose.foundation.shape.CircleShape,
                    ),
            ) {
                Icon(Icons.Outlined.Add, tr("发起队伍", "Create team"), tint = pine)
            }
        }
        load.Status { load.launch { fetch() } }
        when {
            main != null -> {
                val planId = main.getString("id")
                val time = main.tripDate("meet_at") ?: main.tripDate("starts_at")
                Column(
                    Modifier.clickable { nav.plan(planId) },
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    if (time != null)
                        Text(
                            time.format(DateTimeFormatter.ofPattern("M月d日 EEEE")),
                            color = secondary,
                        )
                    when {
                        main.str("application_status") == "pending" ->
                            Text("报名待审核", fontSize = 32.sp, fontWeight = FontWeight.Bold)
                        main.str("application_status") == "reconfirm" ||
                            main.str("home_attention") == "route_unavailable" ->
                            Text("行程有变更", fontSize = 32.sp, fontWeight = FontWeight.Bold)
                        time != null ->
                            Row(verticalAlignment = Alignment.Bottom) {
                                Text(
                                    time.format(DateTimeFormatter.ofPattern("H:mm")),
                                    fontWeight = FontWeight.SemiBold,
                                    fontSize = 64.sp,
                                    lineHeight = 72.sp,
                                )
                                Text(
                                    if (main.isNull("meet_at")) "出发" else "集合",
                                    Modifier.padding(10.dp),
                                    fontSize = 22.sp,
                                    fontWeight = FontWeight.Bold,
                                )
                            }
                    }
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(main.tripName(), fontSize = 22.sp, fontWeight = FontWeight.SemiBold)
                        Icon(
                            Icons.Outlined.ChevronRight,
                            null,
                            Modifier.size(20.dp),
                            tint = secondary.copy(alpha = .68f),
                        )
                    }
                    Text(
                        when {
                            main.str("lifecycle") == "confirmed" -> "已成行"
                            "confirm" in main.options("allowed_actions") -> "人数已达标，待确认成行"
                            else -> "等待成行"
                        },
                        color = secondary,
                    )
                    Landscape(live?.rows("members")?.size ?: 0)
                }
                live?.let { team ->
                    Row(
                        Modifier.fillMaxWidth().padding(bottom = 4.dp).clickable {
                            nav.go(Page("live", planId))
                        },
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Row(horizontalArrangement = Arrangement.spacedBy((-10).dp)) {
                            team.rows("members").take(4).forEach {
                                val url = it.str("avatar_url")
                                Box(
                                    Modifier.size(36.dp)
                                        .clip(CircleShape)
                                        .background(
                                            if (isSystemInDarkTheme()) Color(0xff414145)
                                            else Color(0xffdfdfe1)
                                        )
                                        .border(
                                            2.dp,
                                            MaterialTheme.colorScheme.background,
                                            CircleShape,
                                        ),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Icon(
                                        Icons.Filled.Person,
                                        null,
                                        Modifier.size(22.dp),
                                        tint = Color(0xff85858b),
                                    )
                                    if (url.startsWith("https://"))
                                        AsyncImage(
                                            url,
                                            null,
                                            Modifier.fillMaxSize().padding(2.dp).clip(CircleShape),
                                            contentScale = ContentScale.Crop,
                                        )
                                }
                            }
                        }
                        Text(
                            "  ${team.rows("members").size} 人同行",
                            Modifier.weight(1f),
                            fontWeight = FontWeight.Bold,
                        )
                        val button =
                            Modifier.size(36.dp)
                                .border(
                                    .7.dp,
                                    secondary.copy(alpha = .18f),
                                    androidx.compose.foundation.shape.CircleShape,
                                )
                        if (team.str("role") == "leader") {
                            IconButton({ nav.go(Page("live", planId, "invite")) }, button) {
                                Icon(
                                    Icons.Outlined.PersonAdd,
                                    "邀请队友",
                                    Modifier.size(20.dp),
                                    tint = pine,
                                )
                            }
                            Spacer(Modifier.width(6.dp))
                        }
                        if (team.str("room_id").isNotBlank())
                            IconButton({ nav.room(team.getString("room_id")) }, button) {
                                Icon(
                                    Icons.Outlined.ChatBubbleOutline,
                                    "队伍聊天",
                                    Modifier.size(20.dp),
                                    tint = pine,
                                )
                            }
                    }
                }
                val confirmKey = remember(planId, main.optInt("revision")) { uuid() }
                live?.rows("requests")?.firstOrNull()?.let { req ->
                    Link(
                        (req.optJSONObject("user")?.str("display_name")
                            ?: req.str("name").ifBlank { "新队友" }) + " 申请加入",
                        Icons.Outlined.PersonAdd,
                    ) {
                        nav.go(Page("live", planId))
                    }
                }
                if ("confirm" in main.options("allowed_actions"))
                    Button(
                        onClick = {
                            load.launch {
                                Api.post(
                                    "hiking/plans/$planId/confirm/",
                                    obj("revision" to main.getInt("revision")),
                                    confirmKey,
                                )
                                fetch()
                            }
                        },
                        enabled = !load.busy,
                        modifier = Modifier.fillMaxWidth().height(62.dp),
                        colors = ButtonDefaults.buttonColors(containerColor = pine),
                    ) {
                        Icon(Icons.Outlined.Verified, null, Modifier.size(21.dp))
                        Spacer(Modifier.width(8.dp))
                        Text("确认成行", fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                    }
                else {
                    val started =
                        main.str("lifecycle") == "confirmed" &&
                            main.tripDate("starts_at")?.toInstant()?.isAfter(Instant.now()) ==
                                false &&
                            !live?.str("room_id").isNullOrBlank()
                    val label =
                        when {
                            main.str("application_status") == "pending" -> "查看申请"
                            main.str("application_status") == "reconfirm" ||
                                main.str("home_attention") == "route_unavailable" -> "查看变更"
                            started -> "查看队友"
                            else -> "查看计划"
                        }
                    Button(
                        {
                            if (label == "查看队友")
                                live?.let { nav.go(Page("positions", it.getString("room_id"))) }
                            else nav.plan(planId)
                        },
                        Modifier.fillMaxWidth().height(62.dp),
                        colors = ButtonDefaults.buttonColors(containerColor = pine),
                    ) {
                        Icon(
                            if (started) Icons.Outlined.Map else Icons.Outlined.CalendarMonth,
                            null,
                            Modifier.size(21.dp),
                        )
                        Spacer(Modifier.width(8.dp))
                        Text(label, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
                plans
                    .filterNot { it === main }
                    .forEach { plan ->
                        Link(plan.tripName(), caption = subtitle(plan)) {
                            selected = plan.str("id")
                        }
                    }
            }
            load.busy -> Loading()
            load.problem == null -> {
                Box {
                    TextButton({ menu = true }) {
                        Text(if (weekend) "本周末" else "最近出发", fontSize = 17.sp, color = pine)
                        Icon(Icons.Outlined.ExpandMore, null)
                    }
                    DropdownMenu(menu, { menu = false }) {
                        listOf("最近出发", "本周末").forEachIndexed { i, v ->
                            DropdownMenuItem(
                                { Text(v) },
                                {
                                    menu = false
                                    weekend = i == 1
                                },
                            )
                        }
                    }
                }
                Landscape()
                suggestions.firstOrNull()?.let { first ->
                    Text(
                        first.tripName(),
                        Modifier.clickable { nav.plan(first.getString("id")) },
                        fontSize = 28.sp,
                        fontWeight = FontWeight.Bold,
                    )
                    Text(subtitle(first), color = secondary)
                    suggestions.drop(1).forEach { p ->
                        Link(p.tripName(), caption = subtitle(p)) { nav.plan(p.getString("id")) }
                    }
                }
                    ?: Column(verticalArrangement = Arrangement.spacedBy(14.dp)) {
                        Text(
                            if (weekend) "本周末暂无招募" else "暂时没有招募中的队伍",
                            fontSize = 22.sp,
                            fontWeight = FontWeight.Bold,
                        )
                        Primary(if (weekend) "查看最近出发" else "发起队伍") {
                            if (weekend) weekend = false else nav.create()
                        }
                    }
            }
        }
        Column {
            Link("找同行", Icons.Outlined.Search) { nav.open("find") }
            if (Api.userId == null) Link("登录查看我的队伍", Icons.Outlined.AccountCircle) { nav.login() }
            else {
                Link("加入队伍", Icons.Outlined.QrCodeScanner) { nav.open("join") }
                Link("我的计划", Icons.Outlined.CalendarToday) { nav.open("mine") }
            }
        }
    }
}

@Composable
internal fun DiscoverPlans(nav: Navigation) {
    val filters =
        listOf("" to "全部", "easy" to "简单", "moderate" to "中等", "hard" to "困难", "expert" to "高强度")
    var selected by remember { mutableStateOf(filters.first().first) }
    var seats by remember { mutableStateOf(false) }
    var cursor by remember { mutableStateOf("") }
    var data by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    val load = task()
    val path =
        "hiking/plans/?limit=20" +
            (if (selected != "") "&difficulty=$selected" else "") +
            (if (seats) "&seats_available=true" else "")
    suspend fun fetch(more: Boolean = false) {
        val page = Api.get(path + (if (more) "&cursor=" + Uri.encode(cursor) else ""))
        data = (if (more) data else emptyList()) + page.rows()
        cursor = page.str("next_cursor")
    }
    LaunchedEffect(path) {
        data = emptyList()
        cursor = ""
        load.run { fetch() }
    }
    Column {
        Bar(tr("找同行", "Find companions"), nav::back) {
            IconButton({ nav.create() }) { Icon(Icons.Outlined.Add, "发起队伍", tint = pine) }
        }
        LazyRow(
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            contentPadding = PaddingValues(horizontal = 16.dp),
        ) {
            items(filters) { (k, title) ->
                FilterChip(selected == k, { selected = k }, { Text(title) })
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Checkbox(seats, { seats = it })
            Text("仅看有余位")
            Spacer(Modifier.weight(1f))
            TextButton({ nav.open("plaza") }) { Text("同行广场") }
            TextButton({ nav.open("mine") }) { Text("我的计划") }
        }
        load.Status { load.launch { fetch() } }
        if (data.isEmpty() && !load.busy && load.problem == null)
            Empty("暂时没有招募中的队伍", icon = Icons.Outlined.Groups) { Primary("发起队伍") { nav.create() } }
        LazyColumn(contentPadding = PaddingValues(horizontal = 20.dp)) {
            items(data) { plan ->
                Link(plan.tripName(), caption = subtitle(plan)) { nav.plan(plan.getString("id")) }
            }
            if (cursor.isNotBlank())
                item { TextButton({ load.launch { fetch(true) } }) { Text("加载更多") } }
        }
    }
}

private fun preview(plan: JSONObject): List<List<Pair<Double, Double>>> {
    val lines = plan.optJSONArray("route_preview_lines") ?: return emptyList()
    return (0 until lines.length()).mapNotNull { i ->
        val line = lines.optJSONArray(i) ?: return@mapNotNull null
        (0 until line.length()).mapNotNull { j ->
            line.optJSONArray(j)?.let { it.optDouble(1) to it.optDouble(0) }
        }
    }
}

@Composable
internal fun PlanDetail(nav: Navigation, id: String) {
    val base = "hiking/plans/$id/"
    var plan by remember { mutableStateOf<JSONObject?>(null) }
    var confirm by remember { mutableStateOf("") }
    var note by remember { mutableStateOf("") }
    var accepted by remember { mutableStateOf(false) }
    val load = task()
    val submit = task()
    val context = LocalContext.current
    suspend fun refresh() {
        plan = Api.get(base)
    }
    LaunchedEffect(id) { load.run { refresh() } }
    Column {
        Bar("同行计划", nav::back)
        load.Status { load.launch { refresh() } }
        submit.Status()
        val p = plan ?: return@Column
        val actions = p.options("allowed_actions")
        val labels =
            linkedMapOf(
                "apply" to "申请加入",
                "refresh" to "更新申请",
                "reconfirm" to "接受新安排",
                "withdraw" to "退出行程",
                "confirm" to "确认成行",
                "publish" to "发布计划",
                "close_signup" to "停止报名",
                "cancel" to "取消行程",
            )
        Column(
            Modifier.verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Text(p.tripName(), fontSize = 29.sp, fontWeight = FontWeight.Bold)
            Text(subtitle(p), color = secondary)
            val lines = remember(p) { preview(p) }
            if (lines.isEmpty()) Landscape()
            else
                TrailMap(
                    Modifier.fillMaxWidth().height(205.dp).clip(RoundedCornerShape(18.dp)),
                    lines = lines,
                )
            listOf(
                    "destination_name" to "目的地",
                    "route_title" to "线路",
                    "intro" to "行程简介",
                    "public_meet_area" to "集合区域",
                    "requirements" to "报名要求",
                    "equipment" to "装备",
                    "transport_note" to "交通",
                    "cancellation_note" to "取消说明",
                    "cancel_reason" to "取消原因",
                )
                .forEach { (k, label) -> if (p.str(k).isNotBlank()) Text("$label   ${p.str(k)}") }
            listOf(
                    "signup_ends_at" to "报名截止",
                    "meet_at" to "集合",
                    "starts_at" to "出发",
                    "ends_eta" to "预计结束",
                )
                .forEach { (k, label) ->
                    p.tripDate(k)?.let { Text("$label    ${it.format(datePattern)}") }
                }
            Text("成行人数   ${p.optInt("min_people")} – ${p.optInt("max_people")} 人")
            if (!p.isNull("cost_low_minor"))
                Text(
                    "预计费用  ${p.str("currency")}  ${p.optInt("cost_low_minor")/100.0} – ${p.optInt("cost_high_minor")/100.0}"
                )
            if ("briefing" in actions) {
                Link("查看行前卡", Icons.Outlined.Assignment) { nav.go(Page("briefing", id)) }
                if (p.str("visibility") != "private")
                    Link("查看队伍", Icons.Outlined.Groups) { nav.go(Page("live", id)) }
                if (p.str("lifecycle") == "confirmed")
                    Primary("开始徒步", !submit.busy) {
                        submit.launch {
                            val line =
                                if (p.str("route_id").isBlank()) emptyList()
                                else {
                                    val data = Api.get("hiking/routes/${p.getString("route_id")}/")
                                    val route = Route(data)
                                    check(route.version == p.str("route_version_id")) {
                                        "线路有变化，请重新核对行程"
                                    }
                                    cn.zhaodk.hiking.explore.SegmentedTrack(
                                        RouteStore(context).reference(route)
                                    )
                                }
                            nav.record(id, line)
                        }
                    }
            }
            if ("edit" in actions) Link("编辑计划", Icons.Outlined.Edit) { nav.go(Page("edit", id)) }
            if ("manage" in actions && p.str("visibility") == "invite")
                Link("邀请链接", Icons.Outlined.Link) { nav.go(Page("invites", id)) }
            if ("manage" in actions)
                Link("报名管理", Icons.Outlined.People) { nav.go(Page("applications", id)) }
            if (p.str("destination_id").isNotBlank())
                Link("同行广场", Icons.Outlined.Landscape) {
                    nav.go(Page("plaza", p.getString("destination_id")))
                }
            labels.forEach { (key, label) ->
                if (key in actions)
                    Primary(label, !submit.busy) {
                        if (Api.userId == null || Api.guest) nav.login()
                        else {
                            note = ""
                            accepted = false
                            confirm = key
                        }
                    }
            }
        }
        val key = confirm
        if (key.isNotBlank())
            AlertDialog(
                onDismissRequest = { confirm = "" },
                title = { Text(labels[key].orEmpty()) },
                text = {
                    Column {
                        Text(p.tripName())
                        if (key == "apply" || key == "cancel")
                            OutlinedTextField(
                                note,
                                { note = it.take(300) },
                                label = { Text(if (key == "cancel") "取消原因" else "报名留言") },
                            )
                        if (key == "apply" || key == "refresh")
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                Checkbox(accepted, { accepted = it })
                                Text("已阅读并同意行程安排和报名要求")
                            }
                    }
                },
                confirmButton = {
                    TextButton(
                        {
                            confirm = ""
                            submit.launch {
                                val rev = obj("revision" to p.getInt("revision"))
                                val journey =
                                    obj("itinerary_revision" to p.getInt("itinerary_revision"))
                                val (path, body) =
                                    when (key) {
                                        "apply" ->
                                            "applications" to
                                                journey
                                                    .put("rules_accepted", accepted)
                                                    .put("note", note)
                                        "refresh" ->
                                            "my-application/refresh" to
                                                journey.put("rules_accepted", accepted)
                                        "withdraw" ->
                                            "my-application/withdraw" to obj("keep_solo" to false)
                                        "reconfirm" ->
                                            "my-application/reconfirm" to
                                                journey.put("decision", "accept")
                                        "cancel" -> "cancel" to rev.put("reason", note)
                                        else -> key.replace('_', '-') to rev
                                    }
                                Api.post(base + path + "/", body)
                                if (key == "withdraw") nav.back() else refresh()
                            }
                        },
                        enabled =
                            when (key) {
                                "cancel" -> note.isNotBlank()
                                "apply",
                                "refresh" -> accepted
                                else -> true
                            },
                    ) {
                        Text("确认")
                    }
                },
                dismissButton = { TextButton({ confirm = "" }) { Text("取消") } },
            )
    }
}
