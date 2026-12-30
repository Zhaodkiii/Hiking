package cn.zhaodk.hiking

import androidx.compose.animation.core.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.*
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.*
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.*
import cn.zhaodk.hiking.recording.*
import coil.compose.AsyncImage
import java.text.DecimalFormat
import java.time.*
import kotlinx.coroutines.*
import org.json.*

private val pine = Color(0xff09634e)

@Composable
fun ProfilePage(push: (String) -> Unit, editor: (Boolean) -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val session by Api.session.collectAsState()
    val formal = Api.userId != null && !Api.guest
    var data by remember { mutableStateOf<JSONObject?>(null) }
    var canManage by remember { mutableStateOf(false) }
    var edit by remember { mutableStateOf(false) }

    var msg by remember { mutableStateOf("") }
    var look by remember { mutableStateOf(ctx.localLook()) }
    val profile = data?.optJSONObject("profile")
    val store = remember { Store.get(ctx) }
    val version by store.historyRevision.collectAsState()
    var recent by remember { mutableStateOf(listOf<Hike>()) }
    val surface = MaterialTheme.colorScheme.background
    var awards by remember { mutableStateOf(false) }
    var monthly by remember { mutableStateOf(false) }
    val number = remember { DecimalFormat("#,##0.#") }
    val zone = ZoneId.of("Asia/Shanghai")
    val year = LocalDate.now(zone).year
    val annual = data?.optJSONObject("annual")
    val remote = annual?.optJSONArray("activity_ids") ?: JSONArray()
    val ids = (0 until remote.length()).map { remote.optString(it).lowercase() }.toSet()
    val local =
        recent.filter {
            Instant.ofEpochMilli(it.start).atZone(zone).year == year && it.id.lowercase() !in ids
        }
    val months =
        List(12) { i ->
            (annual?.optJSONArray("months")?.optDouble(i, 0.0) ?: 0.0) +
                local
                    .filter { Instant.ofEpochMilli(it.start).atZone(zone).monthValue == i + 1 }
                    .sumOf { it.totals.meters }
        }
    val count = (annual?.optInt("count") ?: 0) + local.size
    val km = months.sum() / 1000
    val ascent = (annual?.optDouble("ascent", 0.0) ?: 0.0) + local.sumOf { it.totals.ascent }
    val hours =
        ((annual?.optDouble("seconds", 0.0) ?: 0.0) + local.sumOf { it.activeMs } / 1000.0) / 3600
    val values = listOf(count.toDouble(), km, ascent)
    val medals = data?.optJSONArray("medals")
    LaunchedEffect(version) {
        recent =
            withContext(Dispatchers.IO) {
                store.list(Api.userId.orEmpty()).filterNot { it.imported }
            }
    }
    suspend fun load() {
        msg = ""
        try {
            data = Api.get("hiking/me/profile/")
            val cloud = data?.optJSONObject("profile")?.optJSONObject("avatar_look")
            if (cloud != null) {
                look = Look.read(cloud)
                ctx.getSharedPreferences("avatar", 0)
                    .edit()
                    .putString(lookKey(), look.json().toString())
                    .apply()
            }
        } catch (e: Exception) {
            if (e !is CancellationException) msg = "资料加载失败，轻点重试"
        }
    }
    LaunchedEffect(formal) { if (formal) load() }
    LaunchedEffect(formal) {
        if (formal)
            runCatching { Api.get("admin/hiking-capabilities/").getJSONArray("allowed_actions") }
                .onSuccess { a ->
                    canManage = (0 until a.length()).any { a.optString(it) == "view" }
                }
    }
    val scroll = rememberScrollState()
    DisposableEffect(edit) {
        editor(edit)
        onDispose { if (edit) editor(false) }
    }
    Box(Modifier.fillMaxSize()) {
        Column(
            Modifier.fillMaxSize()
                .verticalScroll(scroll)
                .navigationBarsPadding()
                .padding(bottom = 98.dp)
        ) {
            Box(Modifier.fillMaxWidth().height(342.dp)) {
                Image(
                    painterResource(R.drawable.meadow),
                    null,
                    Modifier.matchParentSize(),
                    contentScale = ContentScale.FillBounds,
                )
                Box(
                    Modifier.matchParentSize()
                        .background(
                            Brush.linearGradient(
                                listOf(
                                    Color.White.copy(.95f),
                                    Color.White.copy(.54f),
                                    Color.Transparent,
                                ),
                                start = Offset(0f, 560f),
                                end = Offset(790f, 290f),
                            )
                        )
                        .background(
                            Brush.verticalGradient(.84f to Color.Transparent, 1f to surface)
                        )
                )
                Box(
                    Modifier.align(Alignment.BottomEnd)
                        .padding(end = 18.dp, bottom = 32.dp)
                        .size(161.dp, 208.dp)
                        .clickable { push("wardrobe") }
                ) {
                    Box(
                        Modifier.align(Alignment.BottomCenter)
                            .padding(bottom = 8.dp)
                            .size(100.dp, 12.dp)
                            .blur(6.dp)
                            .background(Color.Black.copy(.18f), CircleShape)
                    )
                    HikerModel(look, Modifier.matchParentSize(), 0f, animated = !edit && !awards)
                }
                Column(
                    Modifier.align(Alignment.BottomStart)
                        .padding(
                            start = 20.dp,
                            end = 160.dp,
                            bottom = if (formal) 59.dp else 65.dp,
                        ),
                    verticalArrangement = Arrangement.spacedBy(if (formal) 7.dp else 10.dp),
                ) {
                    Box(
                        Modifier.size(62.dp)
                            .clip(CircleShape)
                            .background(Color(0xffa4dfcc))
                            .border(2.dp, Color.White, CircleShape)
                            .clickable { push("wardrobe") },
                        contentAlignment = Alignment.TopCenter,
                    ) {
                        if (
                            profile != null &&
                                !profile.isNull("avatar_url") &&
                                profile.optString("avatar_url").isNotBlank()
                        ) {
                            AsyncImage(
                                profile.optString("avatar_url"),
                                "头像",
                                Modifier.matchParentSize(),
                                contentScale = ContentScale.Crop,
                            )
                        } else {
                            HikerModel(
                                look,
                                Modifier.wrapContentSize(Alignment.TopCenter, unbounded = true)
                                    .offset(y = (-3).dp)
                                    .requiredSize(114.dp, 176.dp),
                                0f,
                            )
                        }
                    }
                    Row(
                        Modifier.heightIn(min = 43.dp).clickable {
                            if (formal) edit = profile != null else push("login")
                        },
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            if (formal)
                                profile?.optString("nickname")?.ifBlank { null }
                                    ?: session?.optString("display_name")
                                    ?: "我的"
                            else tr("登录", "Sign in"),
                            fontSize = 23.sp,
                            fontWeight = FontWeight.Bold,
                            color = Color.Black,
                            maxLines = 2,
                        )
                        if (profile?.optBoolean("verified") == true) {
                            Icon(
                                Icons.Default.Verified,
                                "已认证",
                                Modifier.padding(start = 5.dp).size(19.dp),
                                tint = Color(0xff007aff),
                            )
                        }
                        if (formal)
                            Icon(
                                Icons.Default.Edit,
                                "编辑资料",
                                Modifier.padding(start = 5.dp).size(18.dp),
                                tint = Color.Black,
                            )
                    }
                    if (formal)
                        Text(
                            "${data?.optInt("following_count")?:0} 关注     ${data?.optInt("follower_count")?:0} 粉丝",
                            fontSize = 14.sp,
                            color = Color.Black,
                        )
                    Row(
                        Modifier.clip(CircleShape)
                            .background(Color.White.copy(.9f))
                            .clickable { push("wardrobe") }
                            .padding(horizontal = 14.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(Icons.Outlined.Checkroom, null, Modifier.size(21.dp), pine)
                        Text(
                            "  徒步形象 ",
                            fontWeight = FontWeight.Bold,
                            fontSize = 15.sp,
                            color = pine,
                        )
                        Icon(Icons.Default.ChevronRight, null, Modifier.size(18.dp), pine)
                    }
                }
            }
            Column(
                Modifier.padding(horizontal = 20.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                if (!profile?.optString("bio").isNullOrBlank())
                    Text(
                        profile!!.optString("bio"),
                        Modifier.padding(top = 12.dp),
                        fontSize = 15.sp,
                        color = Color.Gray,
                    )
                if (msg != "") TextButton({ scope.launch { load() } }) { Text(msg) }
                ProfileYear(
                    count,
                    km,
                    ascent,
                    hours,
                    months,
                    formal && data == null,
                    number,
                    monthly,
                ) {
                    monthly = !monthly
                }
                HorizontalDivider()
                Row {
                    val labels = listOf("路线与活动", "收藏线路", "离线下载", "我的计划")
                    listOf(
                            Icons.Outlined.Map,
                            Icons.Outlined.BookmarkBorder,
                            Icons.Outlined.Download,
                            Icons.Outlined.CalendarMonth,
                        )
                        .forEachIndexed { i, ic ->
                            Column(
                                Modifier.weight(1f).clickable {
                                    push(
                                        if (!formal && i == 3) "login"
                                        else
                                            listOf("history", "favorites", "offline", "plan:mine")[
                                                i]
                                    )
                                },
                                horizontalAlignment = Alignment.CenterHorizontally,
                                verticalArrangement = Arrangement.spacedBy(7.dp),
                            ) {
                                Icon(
                                    ic,
                                    null,
                                    Modifier.size(26.dp),
                                    MaterialTheme.colorScheme.primary,
                                )
                                Text(labels[i], fontSize = 13.sp, fontWeight = FontWeight.Medium)
                            }
                        }
                }
                HorizontalDivider()
                ProfileAwards(medals, values, awards) { awards = it }
                ProfileRecent(recent, version, store, formal, push)
                cn.zhaodk.hiking.social.RecommendedHikers { push("plan:author:$it") }
                if (canManage) TextButton({ push("destinations") }) { Text("地点管理") }
                listOf(
                        "导入" to "history-import",
                        "发起队伍" to "plan:new:",
                        "联系人" to "plan:contacts",
                        "我的同行" to "plan:outings",
                        "云端记录与恢复" to "cloud",
                        "通知中心" to "notifications",
                    )
                    .forEach { (name, id) ->
                        HorizontalDivider()
                        Row(
                            Modifier.fillMaxWidth()
                                .clickable {
                                    push(if (!formal && id != "history-import") "login" else id)
                                }
                                .padding(vertical = 7.dp)
                        ) {
                            Icon(
                                when (id) {
                                    "history-import" -> Icons.Outlined.IosShare
                                    "plan:new:" -> Icons.Outlined.PersonAdd
                                    "plan:contacts" -> Icons.Outlined.Contacts
                                    "plan:outings" -> Icons.Outlined.Groups
                                    "cloud" -> Icons.Outlined.CloudDownload
                                    else -> Icons.Outlined.Notifications
                                },
                                null,
                                Modifier.size(20.dp),
                            )
                            Text(name, Modifier.weight(1f).padding(start = 10.dp), fontSize = 17.sp)
                            Icon(Icons.Default.ChevronRight, null, tint = Color.Gray)
                        }
                    }
            }
        }
        Row(
            Modifier.align(Alignment.TopEnd)
                .padding(top = trailInset(), end = 14.dp)
                .shadow(1.dp, CircleShape)
                .background(Color.White.copy(.76f))
                .border(.5.dp, Color.Black.copy(.13f), CircleShape)
        ) {
            if (profile != null && !profile.isNull("public_id"))
                IconButton({ push("plan:author:" + profile.getString("public_id")) }) {
                    Icon(Icons.Outlined.Visibility, "预览主页", tint = Color.Black)
                }
            IconButton({ push("settings") }, Modifier) {
                Icon(Icons.Outlined.Settings, "设置", tint = Color.Black)
            }
        }
    }
    if (edit && profile != null)
        EditHiker(profile, look, { edit = false }, { scope.launch { load() } }) {
            data = it
            edit = false
            scope.launch { load() }
        }
}

@Composable
fun Wardrobe(back: () -> Unit) {
    val ctx = LocalContext.current
    val owner = Api.userId
    val sync = owner != null && !Api.guest
    val key = lookKey()
    val prefs = remember { ctx.getSharedPreferences("avatar", 0) }
    var look by remember { mutableStateOf(ctx.localLook()) }
    var tab by remember { mutableIntStateOf(0) }
    var angle by remember { mutableFloatStateOf(0f) }
    val yaw by animateFloatAsState(angle, spring(.88f, 540f), label = "wardrobe rotation")
    var error by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var changed by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    fun cache(chosen: Look) {
        prefs.edit().putString(key, chosen.json().toString()).apply()
    }
    LaunchedEffect(key) {
        if (sync)
            try {
                val result = Api.get("hiking/me/plaza-look/").optJSONObject("look")
                if (result != null && !changed && !busy && owner == Api.userId) {
                    look = Look.read(result)
                    cache(look)
                }
            } catch (e: Exception) {
                if (e is CancellationException) {
                    throw e
                }
                if (!changed) error = "未能读取云端形象，暂时使用本机搭配。"
            }
    }
    fun choose(newLook: Look) {
        if (!busy) {
            changed = true
            look = newLook
            error = ""
        }
    }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val top = trailInset()
        val bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
        val available = maxHeight - top - bottom
        val compact = available < 660.dp
        val panel =
            (available * .435f)
                .coerceAtLeast(if (LocalDensity.current.fontScale > 1.35f) 400.dp else 310.dp)
                .coerceAtMost(available * .57f)
        val stage = available - panel
        Image(
            painterResource(R.drawable.meadow),
            null,
            Modifier.fillMaxWidth().height(stage + top + 30.dp),
            contentScale = ContentScale.Crop,
        )
        Box(Modifier.fillMaxWidth().height(top + stage)) {
            Box(
                Modifier.align(Alignment.BottomCenter)
                    .padding(bottom = stage * .044f)
                    .size(stage * .36f, stage * .059f)
                    .blur(7.dp)
                    .background(Color.Black.copy(.27f), CircleShape)
            )
            HikerModel(
                look,
                Modifier.align(Alignment.BottomCenter)
                    .fillMaxWidth()
                    .height(stage * .818f)
                    .padding(bottom = 6.dp)
                    .semantics {
                        contentDescription = "形象预览，左右拖动旋转"
                        customActions =
                            listOf(
                                CustomAccessibilityAction("左转") {
                                    angle -= 45f
                                    true
                                },
                                CustomAccessibilityAction("右转") {
                                    angle += 45f
                                    true
                                },
                            )
                    },
                yaw,
                animated = true,
            ) {
                angle += it
            }
            Row(
                Modifier.align(Alignment.BottomCenter)
                    .padding(bottom = stage * .11f)
                    .width(minOf(this@BoxWithConstraints.maxWidth * .8f, stage * .68f)),
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                IconButton({ angle -= 45f }) {
                    Icon(
                        Icons.Default.Redo,
                        "左转",
                        Modifier.size(19.dp).graphicsLayer { scaleX = -1f },
                        tint = Color.White,
                    )
                }
                IconButton({ angle += 45f }) {
                    Icon(Icons.Default.Redo, "右转", Modifier.size(19.dp), tint = Color.White)
                }
            }
            val size = if (compact) 48.dp else 66.dp
            Box(
                Modifier.align(Alignment.TopEnd)
                    .padding(top = top + 55.dp, end = 20.dp)
                    .size(size)
                    .shadow(4.dp, CircleShape)
                    .background(Color(0xffa4dfcc))
                    .border(2.dp, Color.White, CircleShape),
                contentAlignment = Alignment.TopCenter,
            ) {
                HikerModel(
                    look,
                    Modifier.wrapContentSize(Alignment.TopCenter, unbounded = true)
                        .offset(y = (-2).dp)
                        .requiredSize(size * 1.68f, size * 2.58f),
                    0f,
                )
            }
            Box(
                Modifier.fillMaxWidth().padding(top = top, start = 8.dp, end = 10.dp).height(48.dp),
                contentAlignment = Alignment.Center,
            ) {
                IconButton(back, Modifier.align(Alignment.CenterStart)) {
                    Icon(Icons.Default.ChevronLeft, "返回", Modifier.size(30.dp), tint = pine)
                }
                Text(
                    "徒步形象",
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 17.sp,
                    color = Color.Black,
                )
                TextButton(
                    {
                        val chosen = look
                        busy = true
                        scope.launch {
                            try {
                                if (sync) Api.put("hiking/me/plaza-look/", chosen.json())
                                cache(chosen)
                                back()
                            } catch (e: Exception) {
                                if (e is CancellationException) {
                                    throw e
                                }
                                error = "保存失败，请检查网络"
                            } finally {
                                busy = false
                            }
                        }
                    },
                    Modifier.align(Alignment.CenterEnd),
                    enabled = !busy,
                ) {
                    if (busy) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                    else
                        Text("保存", fontWeight = FontWeight.SemiBold, fontSize = 17.sp, color = pine)
                }
            }
        }
        Column(
            Modifier.align(Alignment.BottomCenter)
                .fillMaxWidth()
                .height(panel + bottom)
                .clip(RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp))
                .background(MaterialTheme.colorScheme.surface)
                .padding(top = 6.dp)
        ) {
            BoxWithConstraints(Modifier.padding(horizontal = 18.dp).fillMaxWidth()) {
                val span = maxWidth / 4
                val indicator by
                    animateDpAsState(
                        span * tab + (span - 34.dp) / 2,
                        spring(.83f, 560f),
                        label = "wardrobe tab",
                    )
                Row(Modifier.selectableGroup()) {
                    listOf("搭配", "外观", "装备", "特长").forEachIndexed { i, name ->
                        Box(
                            Modifier.weight(1f).height(54.dp).selectable(
                                tab == i,
                                role = Role.Tab,
                            ) {
                                tab = i
                            },
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(
                                name,
                                color =
                                    if (tab == i) MaterialTheme.colorScheme.primary else Color.Gray,
                                fontWeight = FontWeight.SemiBold,
                                fontSize = 17.sp,
                            )
                        }
                    }
                }
                Box(
                    Modifier.align(Alignment.BottomStart)
                        .offset { IntOffset(indicator.roundToPx(), 0) }
                        .size(34.dp, 3.dp)
                        .background(MaterialTheme.colorScheme.primary, CircleShape)
                )
            }
            HorizontalDivider(
                color = Color.Gray.copy(.2f),
                modifier = Modifier.padding(horizontal = 18.dp),
            )
            key(tab) {
                Column(
                    Modifier.fillMaxWidth()
                        .verticalScroll(rememberScrollState())
                        .padding(horizontal = 18.dp, vertical = 15.dp)
                        .padding(bottom = bottom),
                    verticalArrangement = Arrangement.spacedBy(16.dp),
                ) {
                    if (error.isNotEmpty()) Text(error, color = MaterialTheme.colorScheme.error)
                    if (tab == 0 || tab == 2) {
                        val names = if (tab == 0) styles else listOf("轻装", "相机", "登山杖", "地图")
                        names.indices.chunked(4).forEach { indices ->
                            Row(
                                Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(9.dp),
                            ) {
                                indices.forEach { i ->
                                    val item = if (tab == 0) presets[i] else look.copy(gear = i)
                                    val active = if (tab == 0) look.style == i else look.gear == i
                                    val shape = RoundedCornerShape(16.dp)
                                    Column(
                                        Modifier.weight(1f).selectable(active) {
                                            choose(item)
                                            angle = 0f
                                        },
                                        horizontalAlignment = Alignment.CenterHorizontally,
                                        verticalArrangement = Arrangement.spacedBy(5.dp),
                                    ) {
                                        Box(
                                            Modifier.fillMaxWidth()
                                                .aspectRatio(if (tab == 0) .92f else .78f)
                                                .clip(shape)
                                                .background(Color.Gray.copy(.14f))
                                                .then(
                                                    if (active)
                                                        Modifier.border(
                                                            1.5.dp,
                                                            MaterialTheme.colorScheme.primary,
                                                            shape,
                                                        )
                                                    else Modifier
                                                )
                                        ) {
                                            HikerModel(item, Modifier.matchParentSize(), 0f)
                                            if (active)
                                                Icon(
                                                    Icons.Default.CheckCircle,
                                                    null,
                                                    Modifier.align(Alignment.TopEnd)
                                                        .padding(5.dp)
                                                        .size(14.dp)
                                                        .background(Color.White, CircleShape),
                                                    tint = pine,
                                                )
                                        }
                                        Text(
                                            names[i],
                                            fontWeight = FontWeight.Medium,
                                            fontSize = 15.sp,
                                            lineHeight = 18.sp,
                                        )
                                    }
                                }
                                repeat(4 - indices.size) { Spacer(Modifier.weight(1f)) }
                            }
                        }
                    }
                    if (tab < 2)
                        Row(
                            Modifier.fillMaxWidth(),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Text("外套", fontWeight = FontWeight.Bold, fontSize = 15.sp)
                            coats.forEachIndexed { i, rgb ->
                                val label = listOf("橙", "蓝", "杏", "绿", "紫", "红")[i]
                                Box(
                                    Modifier.weight(1f)
                                        .height(44.dp)
                                        .semantics { contentDescription = label }
                                        .selectable(i == look.coat) { choose(look.copy(coat = i)) },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    Box(
                                        Modifier.size(32.dp)
                                            .background(
                                                Color(rgb or 0xff000000.toInt()),
                                                CircleShape,
                                            ),
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        if (i == look.coat)
                                            Icon(Icons.Default.Check, null, tint = Color.White)
                                    }
                                }
                            }
                        }
                    if (tab == 1) {
                        LookPicker("头发", listOf("卷发", "双辫", "短发"), look.hair) {
                            choose(look.copy(hair = it))
                        }
                        LookPicker("帽子", listOf("不戴", "棒球帽", "渔夫帽"), look.hat) {
                            choose(look.copy(hat = it))
                        }
                    }
                    if (tab == 3) {
                        val skills = listOf("徒步", "摄影", "认路", "带队", "观鸟", "露营")
                        skills.indices.chunked(3).forEach { group ->
                            Row(
                                Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(9.dp),
                            ) {
                                group.forEach { i ->
                                    val active = i == look.skill
                                    Box(
                                        Modifier.weight(1f)
                                            .heightIn(min = 46.dp)
                                            .clip(CircleShape)
                                            .background(if (active) pine else Color.Gray.copy(.12f))
                                            .selectable(active) { choose(look.copy(skill = i)) },
                                        contentAlignment = Alignment.Center,
                                    ) {
                                        Text(
                                            skills[i],
                                            color =
                                                if (active) Color.White
                                                else MaterialTheme.colorScheme.onSurface,
                                        )
                                    }
                                }
                            }
                        }
                    }
                    if (tab == 3)
                        Text(
                            if (sync) "公开主页开启时，其他人可在公开单人出行和队伍中看到你的形象与特长。" else "当前形象保存在本机。",
                            fontSize = 13.sp,
                            color = Color.Gray,
                        )
                }
            }
        }
    }
}

@Composable
private fun LookPicker(title: String, items: List<String>, index: Int, select: (Int) -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(title, fontWeight = FontWeight.Bold, fontSize = 15.sp)
        Row(
            Modifier.weight(1f)
                .background(Color.Gray.copy(.14f), CircleShape)
                .padding(3.dp)
                .selectableGroup()
        ) {
            items.forEachIndexed { i, name ->
                Box(
                    Modifier.weight(1f)
                        .heightIn(min = 34.dp)
                        .then(
                            if (i == index)
                                Modifier.shadow(2.dp, CircleShape)
                                    .background(MaterialTheme.colorScheme.surface)
                            else Modifier
                        )
                        .clip(CircleShape)
                        .selectable(i == index) { select(i) },
                    contentAlignment = Alignment.Center,
                ) {
                    Text(name, fontSize = 14.sp)
                }
            }
        }
    }
}
