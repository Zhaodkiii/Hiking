package cn.zhaodk.hiking.social

import android.net.Uri
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items as gridItems
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.zhaodk.hiking.TrailAvatar
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.tr
import cn.zhaodk.hiking.explore.Route
import cn.zhaodk.hiking.explore.RouteDetail
import cn.zhaodk.hiking.explore.RouteRow
import cn.zhaodk.hiking.explore.RouteStore
import cn.zhaodk.hiking.explore.TrailActions
import coil.compose.AsyncImage
import java.time.*
import kotlinx.coroutines.*
import org.json.JSONObject

@Composable
private fun CreatorAvatar(profile: JSONObject, size: Int) {
    val image = profile.str("avatar_url")
    val look = profile.optJSONObject("avatar_look")
    Box(
        Modifier.size(size.dp).clip(CircleShape).background(Color(0xffe7eee8)),
        contentAlignment = Alignment.Center,
    ) {
        if (look != null && image.isBlank()) TrailAvatar(look, Modifier.fillMaxSize())
        else
            AsyncImage(
                image.takeIf { it.startsWith("https://") }
                    ?: "file:///android_asset/TrailPortrait.svg",
                profile.str("nickname"),
                Modifier.fillMaxSize(),
                contentScale = ContentScale.Crop,
            )
    }
}

@Composable
fun RecommendedHikers(open: (String) -> Unit) {
    var hikers by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    LaunchedEffect(Api.userId) {
        try {
            hikers = Api.get("hiking/creators/recommended/").rows()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            hikers = emptyList()
        }
    }
    if (hikers.isEmpty()) return
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(
            tr("推荐创作者", "Recommended creators"),
            Modifier.padding(horizontal = 20.dp),
            fontWeight = FontWeight.SemiBold,
            fontSize = 17.sp,
        )
        LazyRow(
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            contentPadding = PaddingValues(horizontal = 20.dp),
        ) {
            items(hikers, key = { it.getString("public_id") }) { author ->
                Column(
                    Modifier.width(106.dp)
                        .clip(RoundedCornerShape(18.dp))
                        .background(MaterialTheme.colorScheme.surface)
                        .clickable { open(author.getString("public_id")) }
                        .padding(12.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(5.dp),
                ) {
                    CreatorAvatar(author, 58)
                    Text(
                        author.str("nickname"),
                        maxLines = 1,
                        fontWeight = FontWeight.Bold,
                        fontSize = 14.sp,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(
                        "${author.optInt("route_count")} " + tr("条线路", "routes"),
                        fontSize = 12.sp,
                        color = secondary,
                    )
                }
            }
        }
    }
}

internal fun relationship(profile: JSONObject, update: JSONObject): JSONObject {
    if (
        update.has("relation_revision") &&
            update.optLong("relation_revision") < profile.optLong("relation_revision")
    )
        return profile
    return JSONObject(profile.toString()).apply {
        listOf("following", "follows_me", "is_mutual", "relation_revision", "contact_id").forEach {
            key ->
            if (update.has(key)) put(key, update.get(key))
        }
        if (!optBoolean("following")) {
            put("is_mutual", false)
            remove("contact_id")
        }
    }
}

@Composable
private fun FollowButton(profile: JSONObject, login: () -> Unit, changed: (JSONObject) -> Unit) {
    val id = profile.str("public_id")
    if (profile.optBoolean("is_self") || id == "demo" || !validId(id)) return
    val action = task()
    val following = profile.optBoolean("following")
    FilledTonalButton(
        {
            if (Api.userId == null || Api.guest) login()
            else
                action.launch {
                    val path = "hiking/profiles/$id/follow/"
                    val result = if (following) Api.delete(path) else Api.put(path)
                    changed(relationship(profile, result))
                }
        },
        enabled = !action.busy,
        contentPadding = PaddingValues(horizontal = 16.dp),
    ) {
        Text(
            when {
                profile.optBoolean("is_mutual") -> tr("互相关注", "Mutuals")
                following -> tr("已关注", "Following")
                profile.optBoolean("follows_me") -> tr("回关", "Follow back")
                else -> tr("＋ 关注", "＋ Follow")
            },
            fontWeight = FontWeight.Bold,
            fontSize = 15.sp,
        )
    }
    action.problem?.let { error ->
        AlertDialog(
            { action.problem = null },
            text = { Text(error) },
            confirmButton = { TextButton({ action.problem = null }) { Text(tr("关闭", "Close")) } },
        )
    }
}

@Composable
private fun ReportAction(target: String, route: Boolean, photos: List<String>, login: () -> Unit) {
    var open by remember(target) { mutableStateOf(false) }
    var selected by remember(target) { mutableStateOf(if (route) "route" else "profile") }
    var reason by remember(target) { mutableStateOf("") }
    var done by remember { mutableStateOf(false) }
    val action = task()
    IconButton({ if (Api.userId == null || Api.guest) login() else open = true }) {
        Icon(Icons.Outlined.Flag, tr("举报", "Report"), tint = pine)
    }
    if (open)
        AlertDialog(
            { if (!action.busy) open = false },
            title = { Text(tr("举报", "Report")) },
            text = {
                val choices =
                    if (route)
                        listOf("route" to tr("线路", "Route")) +
                            photos.distinct().mapIndexed { i, s ->
                                s to tr("第 ${i+1} 张照片", "Photo ${i+1}")
                            }
                    else
                        listOf(
                            "profile" to tr("主页", "Profile"),
                            "nickname" to tr("昵称", "Nickname"),
                            "avatar" to tr("头像", "Avatar"),
                            "bio" to tr("简介", "Bio"),
                        )
                Column(Modifier.verticalScroll(rememberScrollState())) {
                    choices.forEach { (key, label) ->
                        Row(
                            Modifier.fillMaxWidth().clickable(enabled = !action.busy) {
                                selected = key
                            },
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            RadioButton(key == selected, { selected = key }, enabled = !action.busy)
                            Text(label)
                        }
                    }
                    OutlinedTextField(
                        reason,
                        { if (it.length <= 500) reason = it },
                        Modifier.fillMaxWidth(),
                        minLines = 3,
                        maxLines = 6,
                        enabled = !action.busy,
                        label = { Text(tr("举报原因", "Reason")) },
                        supportingText = { Text("${reason.length}/500") },
                    )
                    action.Status()
                }
            },
            confirmButton = {
                TextButton(
                    {
                        action.launch {
                            val file = selected.takeIf { route && selected != "route" }
                            Api.post(
                                "hiking/reports/",
                                obj(
                                    "category" to (if (file != null) "photo" else selected),
                                    "target" to target,
                                    "photo" to file,
                                    "reason" to reason.trim(),
                                ),
                            )
                            done = true
                            open = false
                            reason = ""
                        }
                    },
                    enabled = reason.isNotBlank() && !action.busy,
                ) {
                    Text(tr("提交举报", "Submit report"))
                }
            },
            dismissButton = {
                TextButton({ open = false }, enabled = !action.busy) { Text(tr("取消", "Cancel")) }
            },
        )
    if (done)
        AlertDialog(
            { done = false },
            title = { Text(tr("举报已提交", "Report submitted")) },
            confirmButton = { TextButton({ done = false }) { Text(tr("完成", "Done")) } },
        )
}

@Composable
fun PublisherRow(
    versionId: String,
    routeId: String,
    photos: List<String>,
    onPlan: (String) -> Unit,
) {
    var author by remember(versionId, Api.userId) { mutableStateOf<JSONObject?>(null) }
    var updated by remember(versionId) { mutableStateOf("") }
    val load = task()
    suspend fun fetch() {
        if (!validId(versionId)) return
        val data = Api.get("hiking/route-versions/$versionId/publisher/")
        author = data.optJSONObject("profile")
        updated = data.str("updated")
    }
    LaunchedEffect(versionId, Api.userId) { load.run { fetch() } }
    if (load.problem != null) load.Status { load.launch { fetch() } }
    val person = author ?: return
    val id = person.str("public_id")
    Row(
        Modifier.fillMaxWidth().padding(vertical = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            Modifier.weight(1f).clickable { onPlan("author:$id") },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            CreatorAvatar(person, 46)
            Column {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        person.str("nickname"),
                        Modifier.weight(1f, fill = false),
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(tr("  发布者", "  Creator"), fontSize = 12.sp, color = pine)
                }
                Text(
                    tr(
                        "$updated 更新 · ${person.optInt("route_count")} 条公开线路",
                        "$updated · ${person.optInt("route_count")} public routes",
                    ),
                    color = secondary,
                    fontSize = 12.sp,
                )
            }
        }
        FollowButton(person, { onPlan("signin") }) { author = it }
        if (!person.optBoolean("is_self") && id != "demo")
            ReportAction(routeId, true, photos) { onPlan("signin") }
    }
}

@Composable
internal fun Creators(nav: Navigation) {
    val load = task()
    var creators by remember { mutableStateOf<List<JSONObject>?>(null) }
    suspend fun fetch() {
        creators = Api.get("hiking/creators/recommended/").rows()
    }
    LaunchedEffect(Unit) { load.run { fetch() } }
    Column {
        Bar(tr("推荐创作者", "Recommended creators"), nav::back)
        load.Status { load.launch { fetch() } }
        if (creators?.isEmpty() == true)
            Empty(tr("暂无推荐创作者", "No recommended creators"), icon = Icons.Outlined.People)
        LazyColumn(
            contentPadding = PaddingValues(horizontal = 18.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            items(creators.orEmpty()) { profile ->
                val id = profile.getString("public_id")
                Row(
                    Modifier.fillMaxWidth().clickable { nav.go(Page("author", id)) },
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    CreatorAvatar(profile, 58)
                    Column(Modifier.weight(1f)) {
                        Text(profile.str("nickname"), fontWeight = FontWeight.Bold)
                        Text(
                            "${profile.optInt("route_count")} 条公开线路",
                            color = secondary,
                            fontSize = 14.sp,
                        )
                    }
                    FollowButton(profile, nav.login) { updated ->
                        creators = creators?.map { if (it.str("public_id") == id) updated else it }
                    }
                }
            }
        }
    }
}

@Composable
internal fun PublicProfile(
    nav: Navigation,
    id: String,
    direct: (() -> Unit)? = null,
    commands: @Composable () -> Unit = {},
) {
    val context = LocalContext.current
    val store = remember { RouteStore(context) }
    val load = task()
    val action = task()
    var profile by remember { mutableStateOf<JSONObject?>(null) }
    var routes by remember { mutableStateOf<List<Route>>(emptyList()) }
    var cursor by remember { mutableStateOf("") }
    var photoCount by remember { mutableIntStateOf(0) }
    var photoTab by remember { mutableStateOf(false) }
    var selected by remember { mutableStateOf<Route?>(null) }
    suspend fun fetch(more: Boolean = false) {
        try {
            val response =
                Api.get("hiking/profiles/$id/" + if (more) "?cursor=" + Uri.encode(cursor) else "")
            profile = response.getJSONObject("profile")
            if (!more) photoCount = response.optInt("photo_count")
            routes =
                ((if (more) routes else emptyList()) + response.rows().map { Route(it) })
                    .distinctBy { it.id }
            cursor = response.str("next_cursor")
        } catch (e: cn.zhaodk.hiking.core.ApiError) {
            if (e.status in setOf(401, 403, 404)) {
                profile = null
                routes = emptyList()
                cursor = ""
            }
            throw e
        }
    }
    LaunchedEffect(id) { load.run { fetch() } }
    selected?.let { route ->
        RouteDetail(
            route,
            store,
            TrailActions(
                { nav.record("", it) },
                nav::room,
                { value ->
                    if (value == "signin") nav.login()
                    else if (value != "author:$id") nav.go(startPage(false, null, value))
                    else selected = null
                },
                nav.login,
            ),
        ) {
            selected = null
            load.launch { fetch() }
        }
        return
    }
    val person = profile
    val photos =
        remember(routes) {
            routes.flatMap { r -> r.photos.map { r to it } }.distinctBy { it.second.str("file_id") }
        }
    Column(Modifier.background(MaterialTheme.colorScheme.surfaceVariant.copy(alpha = .25f))) {
        Bar(
            if (person?.optBoolean("is_self") == true) tr("主页预览", "Preview")
            else tr("个人主页", "Profile"),
            nav::back,
        ) {
            commands()
            if (person != null && id != "demo" && !person.optBoolean("is_self"))
                ReportAction(id, false, emptyList(), nav.login)
        }
        load.Status { load.launch { fetch() } }
        action.Status()
        if (person == null) return@Column
        LazyVerticalGrid(
            columns = GridCells.Adaptive(104.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
            contentPadding = PaddingValues(bottom = 24.dp),
        ) {
            item(span = { GridItemSpan(maxLineSpan) }) {
                Column(Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surface)) {
                    Box(Modifier.fillMaxWidth().height(226.dp)) {
                        val sky = if (isSystemInDarkTheme()) "TrailSkyDark.svg" else "TrailSky.svg"
                        AsyncImage(
                            "file:///android_asset/$sky",
                            null,
                            Modifier.fillMaxWidth().height(181.dp),
                            contentScale = ContentScale.FillBounds,
                        )
                        Row(
                            Modifier.align(Alignment.BottomStart)
                                .fillMaxWidth()
                                .padding(horizontal = 20.dp),
                            verticalAlignment = Alignment.Bottom,
                        ) {
                            Box(
                                Modifier.border(
                                        3.dp,
                                        MaterialTheme.colorScheme.surface,
                                        CircleShape,
                                    )
                                    .padding(3.dp)
                            ) {
                                CreatorAvatar(person, 76)
                            }
                            Spacer(Modifier.weight(1f))
                            FollowButton(person, nav.login) { profile = it }
                            if (
                                direct != null ||
                                    person.optBoolean("is_mutual") &&
                                        person.str("contact_id").isNotBlank()
                            ) {
                                Spacer(Modifier.width(8.dp))
                                Button(
                                    direct
                                        ?: {
                                            action.launch {
                                                nav.room(
                                                    Api.post(
                                                            CHAT + "direct/",
                                                            obj(
                                                                "contact_id" to
                                                                    person.str("contact_id")
                                                            ),
                                                        )
                                                        .getString("room_id")
                                                )
                                            }
                                        },
                                    colors =
                                        ButtonDefaults.buttonColors(
                                            containerColor = Color(0xff007aff)
                                        ),
                                ) {
                                    Text(tr("私聊", "Chat"), color = Color.White)
                                }
                            }
                        }
                    }
                    Row(
                        Modifier.padding(horizontal = 20.dp, vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(person.str("nickname"), fontWeight = FontWeight.Bold, fontSize = 22.sp)
                        if (person.optBoolean("verified"))
                            Icon(
                                Icons.Outlined.Verified,
                                tr("认证创作者", "Verified creator"),
                                tint = Color(0xff007aff),
                            )
                    }
                    if (person.str("bio").isNotBlank())
                        Text(
                            person.str("bio"),
                            Modifier.padding(horizontal = 20.dp),
                            fontSize = 15.sp,
                            color = secondary,
                        )
                    Spacer(Modifier.height(18.dp))
                }
            }
            item(span = { GridItemSpan(maxLineSpan) }) {
                Row(
                    Modifier.padding(14.dp)
                        .background(
                            MaterialTheme.colorScheme.surfaceVariant,
                            RoundedCornerShape(9.dp),
                        )
                        .padding(3.dp)
                ) {
                    listOf(
                            tr("线路", "Routes") + " " + person.optInt("route_count"),
                            tr("照片", "Photos") + " " + photoCount,
                        )
                        .forEachIndexed { i, label ->
                            val active = photoTab == (i == 1)
                            Text(
                                label,
                                Modifier.weight(1f)
                                    .clip(RoundedCornerShape(7.dp))
                                    .background(
                                        if (active) MaterialTheme.colorScheme.surface
                                        else Color.Transparent
                                    )
                                    .clickable { photoTab = i == 1 }
                                    .padding(6.dp),
                                fontSize = 14.sp,
                                fontWeight = if (active) FontWeight.SemiBold else FontWeight.Normal,
                                textAlign = TextAlign.Center,
                            )
                        }
                }
            }
            if (photoTab)
                gridItems(photos, key = { it.second.getString("file_id") }) { (route, photo) ->
                    var model by remember(photo) { mutableStateOf<ByteArray?>(null) }
                    LaunchedEffect(photo) {
                        try {
                            model = store.photo(route, photo, false)
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            model = null
                        }
                    }
                    Box(
                        Modifier.aspectRatio(1f)
                            .clip(RoundedCornerShape(8.dp))
                            .background(MaterialTheme.colorScheme.surfaceVariant)
                            .clickable { selected = route },
                        contentAlignment = Alignment.Center,
                    ) {
                        if (model != null)
                            AsyncImage(
                                model,
                                route.title,
                                Modifier.fillMaxSize(),
                                contentScale = ContentScale.Crop,
                            )
                        else Icon(Icons.Outlined.Photo, route.title, tint = secondary)
                    }
                }
            else
                gridItems(routes, key = { it.id }, span = { GridItemSpan(maxLineSpan) }) { route ->
                    Box(Modifier.padding(horizontal = 14.dp, vertical = 4.dp)) {
                        RouteRow(route, { selected = route })
                    }
                }
            if (routes.isEmpty() || photoTab && photos.isEmpty())
                item(span = { GridItemSpan(maxLineSpan) }) {
                    Text(
                        if (photoTab) tr("当前线路暂无公开照片", "No public photos")
                        else tr("暂无公开线路", "No public routes"),
                        Modifier.fillMaxWidth().padding(vertical = 26.dp),
                        textAlign = TextAlign.Center,
                        color = secondary,
                    )
                }
            if (cursor.isNotBlank())
                item(span = { GridItemSpan(maxLineSpan) }) {
                    TextButton({ load.launch { fetch(true) } }, enabled = !load.busy) {
                        Text(tr("加载更多", "Load more"))
                    }
                }
        }
    }
}
