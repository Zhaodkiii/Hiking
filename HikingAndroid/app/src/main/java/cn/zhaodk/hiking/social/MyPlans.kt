package cn.zhaodk.hiking.social

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.zhaodk.hiking.core.Api
import java.time.*
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.*
import org.json.JSONObject

internal val planPaper: Color
    @Composable get() = if (isSystemInDarkTheme()) Color(0xff171b18) else Color(0xfff6f4ea)
internal val planSurface: Color
    @Composable get() = if (isSystemInDarkTheme()) Color(0xff212820) else Color(0xfffffdf5)
internal val planInk: Color
    @Composable get() = if (isSystemInDarkTheme()) Color(0xffb5dfce) else Color(0xff1c3d30)
internal val planMoss: Color
    @Composable get() = if (isSystemInDarkTheme()) Color(0xff263c30) else Color(0xffe1eadd)

internal fun JSONObject.planStatus(): String {
    val lifecycle = str("lifecycle")
    when (lifecycle) {
        "cancelled" -> return "已取消"
        "expired" -> return "未成行"
        "completed" -> return "已结束"
        "draft" -> return "草稿"
    }
    when (str("application_status")) {
        "pending" -> return "待审核"
        "accepted" -> return "已加入"
        "reconfirm" -> return "待重新确认"
        "rejected" -> return "未通过"
        "withdrawn" -> return "已退出"
    }
    if (optBoolean("has_route") && !optBoolean("route_available", true)) return "线路待更新"
    val confirmed = lifecycle == "confirmed"
    if (str("visibility") == "private") return if (confirmed) "已成行" else "私人计划"
    val open = str("join_state") == "open"
    val available = optInt("seats_remaining", -1) != 0
    return buildList {
            if (confirmed) add("已成行")
            if (str("visibility") == "invite") add("仅限邀请")
            else add(if (open && available) "公开招募中" else "公开招募")
            if (!open) add("报名已关闭") else if (!available) add("已满员")
        }
        .joinToString(" · ")
}

@Composable
private fun PlanCard(plan: JSONObject, open: () -> Unit) {
    val date = plan.tripDate("starts_at")
    val style = DateTimeFormatter.ofPattern("yyyy年M月d日 H:mm")
    val attention = plan.optBoolean("needs_attention")
    val muted = if (isSystemInDarkTheme()) secondary else Color(0xff586c62)
    Row(
        Modifier.fillMaxWidth()
            .clickable(onClick = open)
            .padding(horizontal = 20.dp, vertical = 21.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Column(
            Modifier.width(48.dp)
                .heightIn(min = 54.dp)
                .background(planMoss, RoundedCornerShape(9.dp)),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center,
        ) {
            if (date != null) {
                Text(
                    "${date.monthValue}月",
                    fontSize = 12.sp,
                    lineHeight = 15.sp,
                    fontWeight = FontWeight.Medium,
                    color = planInk,
                )
                Text(
                    "${date.dayOfMonth}日",
                    fontSize = 21.sp,
                    lineHeight = 25.sp,
                    fontWeight = FontWeight.Bold,
                    color = planInk,
                )
            } else Icon(Icons.Outlined.CalendarMonth, null, tint = planInk)
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(5.dp)) {
            Text(
                plan.tripName(),
                fontSize = 17.sp,
                lineHeight = 21.sp,
                fontWeight = FontWeight.SemiBold,
            )
            val trail = plan.str("route_title").ifBlank { plan.str("destination_name") }
            if (trail.isNotBlank())
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(16.dp),
                ) {
                    Icon(Icons.Outlined.Route, null, Modifier.size(19.dp), tint = muted)
                    Text(trail, color = muted, fontSize = 15.sp, lineHeight = 18.sp)
                }
            if (date != null)
                Text(date.format(style), color = muted, fontSize = 13.sp, lineHeight = 16.sp)
            Text(
                plan.planStatus(),
                Modifier.background(if (attention) Color(0xffffebcf) else planMoss, CircleShape)
                    .padding(horizontal = 8.dp, vertical = 4.dp),
                fontSize = 12.sp,
                lineHeight = 15.sp,
                fontWeight = FontWeight.SemiBold,
                color = if (attention) Color(0xff995902) else planInk,
            )
            if (attention)
                plan.tripDate("action_due_at")?.let {
                    Text("确认截止 ${it.format(style)}", fontSize = 13.sp, color = muted)
                }
        }
        Icon(
            Icons.Outlined.ChevronRight,
            null,
            Modifier.align(Alignment.CenterVertically).size(19.dp),
            tint = secondary.copy(alpha = .44f),
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun MyPlans(nav: Navigation) {
    val filters = listOf("organized", "joined", "applications", "drafts")
    val tabs = listOf("发起", "参加", "报名", "草稿")
    val names = listOf("我发起的计划", "我参加的计划", "我的报名", "未发布草稿")
    val empty = listOf("还没有发起的计划。", "还没有加入的行程。", "还没有提交报名。", "还没有保存到账号的草稿。")
    var index by androidx.compose.runtime.saveable.rememberSaveable { mutableIntStateOf(0) }
    val context = LocalContext.current
    var outings by remember { mutableStateOf(JSONObject()) }
    val trips = task()
    suspend fun refreshTrips() {
        outings = Api.get("hiking/outings/")
    }
    LaunchedEffect(Unit) { trips.run { refreshTrips() } }
    Column(Modifier.fillMaxSize().background(planPaper)) {
        Bar("我的计划", nav::back) {
            IconButton(
                { nav.open("notices") },
                Modifier.padding(end = 8.dp)
                    .size(44.dp)
                    .border(.7.dp, secondary.copy(alpha = .22f), CircleShape),
            ) {
                Icon(Icons.Outlined.NotificationsNone, "行程通知", Modifier.size(26.dp), tint = planInk)
            }
        }
        Row(
            Modifier.padding(horizontal = 16.dp, vertical = 8.dp)
                .background(secondary.copy(alpha = .09f), CircleShape)
                .padding(2.dp)
        ) {
            tabs.forEachIndexed { i, title ->
                val fill by
                    androidx.compose.animation.animateColorAsState(
                        if (i == index) MaterialTheme.colorScheme.surface else Color.Transparent,
                        label = "计划分类",
                    )
                Box(
                    Modifier.weight(1f)
                        .clip(CircleShape)
                        .background(fill)
                        .clickable { index = i }
                        .heightIn(min = 28.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(
                        title,
                        fontWeight = if (i == index) FontWeight.Bold else FontWeight.Medium,
                        fontSize = 13.sp,
                    )
                }
            }
        }
        key(index) {
            val active = filters[index]
            val load = task()
            var data by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
            var cursor by remember { mutableStateOf("") }
            suspend fun fetch(more: Boolean = false) {
                val page =
                    Api.get(
                        "hiking/me/plans/?scope=$active" +
                            if (more) "&cursor=" + android.net.Uri.encode(cursor) else ""
                    )
                data = ((if (more) data else emptyList()) + page.rows()).distinctBy { it.str("id") }
                cursor = page.str("next_cursor")
            }
            LaunchedEffect(Unit) { load.run { fetch() } }
            val drafts = remember {
                if (active != "drafts") emptyList()
                else
                    context
                        .getSharedPreferences("plan-drafts-" + Api.baseUrl.hashCode(), 0)
                        .all
                        .mapNotNull { (key, value) ->
                            val seed = key.removePrefix("${Api.userId}/")
                            if (
                                seed == key ||
                                    (seed != "" && startPage(false, null, seed).kind != "create")
                            )
                                null
                            else runCatching { seed to JSONObject(value as String) }.getOrNull()
                        }
            }
            PullToRefreshBox(
                isRefreshing = load.busy && data.isNotEmpty(),
                onRefresh = {
                    load.launch { fetch() }
                    trips.launch { refreshTrips() }
                },
                modifier = Modifier.fillMaxSize(),
            ) {
                LazyColumn(
                    Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(horizontal = 16.dp, vertical = 34.dp),
                ) {
                    item {
                        Column(
                            Modifier.fillMaxWidth()
                                .heightIn(min = 52.dp)
                                .background(
                                    MaterialTheme.colorScheme.surface,
                                    RoundedCornerShape(26.dp),
                                )
                                .padding(horizontal = 18.dp)
                        ) {
                            trips.Status { trips.launch { refreshTrips() } }
                            outings
                                .rows("invitations")
                                .filter {
                                    it.str("state") == "accepted" && validId(it.str("room_id"))
                                }
                                .forEach { pair ->
                                    Link(
                                        "${pair.str("destination")} · ${pair.str("day")} · 与${pair.str("name")}同行",
                                        Icons.Outlined.People,
                                    ) {
                                        nav.room(pair.str("room_id"))
                                    }
                                }
                            outings.rows("people").forEach { row ->
                                Link(
                                    "${row.str("destination")} · 单人前往",
                                    Icons.Outlined.PersonOutline,
                                    row.str("day"),
                                ) {
                                    nav.go(
                                        Page(
                                            "plaza",
                                            row.str("destination_id"),
                                            ":${row.str("day")}:${row.str("id")}",
                                        )
                                    )
                                }
                            }
                        }
                    }
                    if (drafts.isNotEmpty())
                        item {
                            Text(
                                "此设备上的草稿",
                                Modifier.padding(start = 20.dp, top = 24.dp, bottom = 8.dp),
                                color = secondary,
                                fontWeight = FontWeight.SemiBold,
                            )
                            Column(
                                Modifier.background(planSurface, RoundedCornerShape(24.dp))
                                    .padding(horizontal = 20.dp)
                            ) {
                                drafts.forEach { (seed, draft) ->
                                    Link(
                                        draft.str("title").ifBlank { "未命名计划" },
                                        Icons.Outlined.Edit,
                                        "继续编辑",
                                    ) {
                                        nav.create(seed)
                                    }
                                }
                            }
                        }
                    item {
                        Text(
                            names[index],
                            Modifier.padding(start = 20.dp, top = 26.dp, bottom = 8.dp),
                            fontSize = 16.sp,
                            color = secondary.copy(alpha = .72f),
                            fontWeight = FontWeight.SemiBold,
                        )
                        load.Status { load.launch { fetch() } }
                    }
                    if (data.isEmpty() && !load.busy && load.problem == null)
                        item {
                            Column(
                                Modifier.fillMaxWidth()
                                    .background(planSurface, RoundedCornerShape(26.dp))
                                    .padding(20.dp),
                                verticalArrangement = Arrangement.spacedBy(14.dp),
                            ) {
                                Icon(
                                    listOf(
                                        Icons.Outlined.Event,
                                        Icons.Outlined.People,
                                        Icons.Outlined.Schedule,
                                        Icons.Outlined.Edit,
                                    )[index],
                                    null,
                                    tint = planInk,
                                    modifier = Modifier.size(30.dp),
                                )
                                Text(empty[index], color = secondary)
                                if (index == 0 || index == 3 && drafts.isEmpty())
                                    OutlinedButton({ nav.create() }) { Text("发起队伍") }
                            }
                        }
                    itemsIndexed(data, key = { _, r -> r.getString("id") }) { i, row ->
                        val top = if (i == 0) 26.dp else 0.dp
                        val bottom = if (i == data.lastIndex) 26.dp else 0.dp
                        Surface(
                            color = planSurface,
                            shape = RoundedCornerShape(top, top, bottom, bottom),
                        ) {
                            PlanCard(row) { nav.plan(row.getString("id")) }
                        }
                    }
                    if (cursor.isNotEmpty())
                        item {
                            TextButton({ load.launch { fetch(true) } }, enabled = !load.busy) {
                                Text("加载更多")
                            }
                        }
                }
            }
        }
    }
}
