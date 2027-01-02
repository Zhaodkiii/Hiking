package cn.zhaodk.hiking.explore

import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.AnimationState
import androidx.compose.animation.core.animateTo
import androidx.compose.animation.core.tween
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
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
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import cn.zhaodk.hiking.core.*
import cn.zhaodk.hiking.recording.TrackFiles
import cn.zhaodk.hiking.recording.lines
import cn.zhaodk.hiking.social.Portrait
import cn.zhaodk.hiking.social.CHAT
import cn.zhaodk.hiking.social.validId
import coil.compose.AsyncImage
import coil.request.CachePolicy
import coil.request.ImageRequest
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.*
import org.json.JSONArray
import org.json.JSONObject

internal fun liveMarkers(data: ByteArray): List<JSONObject> {
    val array = JSONArray(data.toString(Charsets.UTF_8))
    require(array.length() <= 10_000)
    val ids = hashSetOf<String>()
    return List(array.length()) { index ->
        val row = array.getJSONObject(index)
        val photos = row.getJSONArray("photos")
        require(row.coords() != null && row.text("id").isNotBlank() && ids.add(row.getString("id")))
        require(photos.length() <= 9 && (0 until photos.length()).all { validId(photos.getString(it)) })
        row
    }
}

internal data class VisitorHike(
    val activity: String = "",
    val summary: JSONObject? = null,
    val updated: Long = 0,
    val lines: List<List<LatLon>> = emptyList(),
    val markers: List<JSONObject> = emptyList(),
    val trackHash: String = "",
    val markerHash: String = "",
    val failed: Boolean = false,
)

private suspend fun JSONObject.liveBytes(limit: Int) =
    signedBytes(JSONObject().put("size", getInt("size")).put("url", getString("url"))
        .put("sha256", getString("sha")), limit)

/** Live links and decoded samples only exist while the selected visitor is visible. */
@Composable
internal fun rememberVisitorHike(visitor: JSONObject?, owner: String?): VisitorHike {
    val id = visitor?.text("session_id")
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var result by remember(id, owner) { mutableStateOf(VisitorHike()) }
    LaunchedEffect(id, owner, lifecycle) {
        if (owner == null || id == null || !validId(id)) return@LaunchedEffect
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            try {
                while (isActive && owner == Api.userId) {
                    try {
                        val response = withContext(AccountScope(owner)) { Api.get("hiking/live/$id/") }
                        if (!response.optBoolean("available")) break
                        val activity = response.uuid("activity")
                        val previous = result.takeIf { it.activity == activity }
                        val track = response.optJSONObject("track")
                        val markers = response.optJSONObject("markers")
                        val trackHash = track?.text("sha").orEmpty()
                        val markerHash = markers?.text("sha").orEmpty()
                        result = withContext(Dispatchers.Default) {
                            VisitorHike(activity, response.getJSONObject("summary"), response.getDouble("updated").toLong(),
                                lines = when {
                                    track == null -> emptyList()
                                    previous?.trackHash == trackHash -> previous.lines
                                    else -> TrackFiles.restore(track.liveBytes(64 shl 20).inputStream(), activity).lines()
                                },
                                markers = when {
                                    markers == null -> emptyList()
                                    previous?.markerHash == markerHash -> previous.markers
                                    else -> liveMarkers(markers.liveBytes(4 shl 20))
                                },
                                trackHash = trackHash, markerHash = markerHash)
                        }
                    } catch (e: CancellationException) { throw e }
                    catch (e: Exception) {
                        if (e is ApiError && e.status in 400..499) break
                        result = if (Instant.now().epochSecond - result.updated > 180) VisitorHike(failed = true)
                            else result.copy(failed = true)
                    }
                    delay(if (result.failed) 15_000 else 60_000)
                }
            } finally { result = VisitorHike() }
        }
    }
    return result
}

@Composable
private fun MarkerPhoto(session: String, file: String) {
    val context = LocalContext.current
    val owner = Api.userId ?: return
    var image by remember(session, file) { mutableStateOf<ImageRequest?>(null) }
    var failed by remember(session, file) { mutableStateOf(false) }
    LaunchedEffect(session, file) {
        try {
            val link = withContext(AccountScope(owner)) { Api.get("hiking/live/$session/photos/$file/") }
            val url = link.getString("url")
            require(url.startsWith("https://"))
            image = ImageRequest.Builder(context).data(url).diskCachePolicy(CachePolicy.DISABLED)
                .memoryCachePolicy(CachePolicy.DISABLED).build()
        } catch (e: CancellationException) { throw e }
        catch (_: Exception) { failed = true }
    }
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        if (failed) Text(tr("照片暂不可用", "Photo unavailable"), color = Color.White)
        else if (image == null) CircularProgressIndicator()
        else AsyncImage(image, tr("照片", "Photo"), Modifier.fillMaxSize(), contentScale = ContentScale.Fit,
            onError = { failed = true })
    }
}

// Project the end of a short flick as well as checking the actual pull distance.
internal fun dismissVisitorCard(distance: Float, velocity: Float) =
    distance > 48f || distance + velocity * .18f > 120f

@Composable
internal fun VisitorPanel(
    visitor: JSONObject,
    hike: VisitorHike,
    marker: JSONObject?,
    clearMarker: () -> Unit,
    following: Boolean,
    follow: () -> Unit,
    profile: (String) -> Unit,
    direct: (String) -> Unit,
    close: () -> Unit,
) {
    val author = visitor.optJSONObject("author")
    val name = author?.text("name").orEmpty()
    val stats = hike.summary
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var busy by remember { mutableStateOf(false) }
    val appear = remember { Animatable(0f) }
    var drag by remember { mutableFloatStateOf(0f) }
    var rebound by remember { mutableStateOf<Job?>(null) }
    val density = LocalDensity.current.density
    LaunchedEffect(Unit) { appear.animateTo(1f, tween(240)) }
    BackHandler { if (marker == null) close() else clearMarker() }
    Surface(Modifier.padding(horizontal = 10.dp).padding(bottom = 6.dp).widthIn(max = 540.dp)
        .fillMaxWidth().graphicsLayer {
            translationY = size.height * (1f - appear.value) + drag
            alpha = appear.value
        }, shape = RoundedCornerShape(28.dp), shadowElevation = 14.dp) {
        Column(Modifier.animateContentSize(tween(240)).padding(horizontal = 17.dp).padding(bottom = 14.dp)) {
            Box(
                Modifier.fillMaxWidth().height(20.dp).draggable(
                    rememberDraggableState { drag = (drag + it).coerceAtLeast(0f) },
                    Orientation.Vertical,
                    startDragImmediately = rebound != null,
                    onDragStarted = { rebound?.cancel() },
                    onDragStopped = { velocity ->
                        val travel = drag / density
                        val speed = velocity / density
                        if (dismissVisitorCard(travel, speed)) {
                            appear.animateTo(0f, tween(240))
                            close()
                        } else {
                            rebound = scope.launch {
                                AnimationState(travel, drawerVelocity(speed, -travel))
                                    .animateTo(0f, drawerSpring) {
                                        drag = value.coerceAtLeast(0f) * density
                                    }
                                rebound = null
                            }
                        }
                    },
                ),
                contentAlignment = Alignment.Center,
            ) {
                Spacer(Modifier.size(38.dp, 4.dp).background(Color.Gray.copy(.4f), CircleShape))
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Row(Modifier.weight(1f).clickable { author?.text("id")?.let(profile) },
                    horizontalArrangement = Arrangement.spacedBy(11.dp), verticalAlignment = Alignment.CenterVertically) {
                    Portrait(name, author?.text("avatar_url").orEmpty(), size = 46, look = visitor.optJSONObject("look") ?: author?.optJSONObject("avatar_look"))
                    Column(Modifier.weight(1f)) {
                        Text("$name  ›", fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(visitor.text("label").ifEmpty { tr("正在共享位置", "Sharing location") }, fontSize = 12.sp, color = muted())
                    }
                }
                if (stats != null) Text(if (stats.text("status") == "paused") tr("已暂停", "Paused") else tr("徒步中", "Hiking"),
                    color = pine(), fontSize = 12.sp, fontWeight = FontWeight.Bold)
                IconButton(close) { Icon(Icons.Outlined.Close, tr("关闭现场信息", "Close visitor info")) }
            }
            Spacer(Modifier.height(12.dp))
            if (marker != null) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Outlined.Flag, null)
                    Text(marker.text("title"), Modifier.weight(1f), fontWeight = FontWeight.Bold, maxLines = 1)
                    TextButton(clearMarker) { Text(tr("返回数据", "Back to stats")) }
                }
                if (marker.text("note").isNotBlank()) Text(marker.text("note"), maxLines = 3, fontSize = 14.sp)
                val photos = marker.getJSONArray("photos")
                if (photos.length() > 0) key(marker.text("id")) {
                    HorizontalPager(rememberPagerState { photos.length() },
                        Modifier.fillMaxWidth().height(174.dp).clip(RoundedCornerShape(16.dp)).background(Color.Black)) {
                        MarkerPhoto(visitor.getString("session_id"), photos.getString(it))
                    }
                }
            } else if (stats != null) {
                val sec = stats.optLong("seconds")
                val values = listOf(
                    tr("距离 km", "km") to "%.2f".format(stats.optDouble("distance") / 1000),
                    tr("时长", "Time") to "%02d:%02d:%02d".format(sec / 3600, sec / 60 % 60, sec % 60),
                    tr("爬升 m", "Ascent m") to "%.0f".format(stats.optDouble("ascent")),
                    tr("海拔 m", "Altitude m") to if (stats.isNull("altitude")) "—" else "%.0f".format(stats.optDouble("altitude")),
                )
                Row(Modifier.fillMaxWidth()) {
                    values.forEach { (label, value) ->
                        Column(Modifier.weight(1f)) {
                            Text(label, fontSize = 12.sp, color = muted())
                            Text(value, fontSize = 15.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                        }
                    }
                }
                if (stats.text("route").isNotBlank()) Text(stats.text("route"), fontSize = 15.sp, fontWeight = FontWeight.Bold)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    val time = Instant.ofEpochSecond(hike.updated).atZone(ZoneId.systemDefault()).format(DateTimeFormatter.ofPattern("HH:mm"))
                    val delayed = hike.failed || Instant.now().epochSecond - hike.updated > 150
                    Text(if (delayed) tr("更新延迟", "Update delayed") else tr("更新于 $time", "Updated $time"),
                        Modifier.weight(1f), color = muted(), fontSize = 12.sp)
                    if (hike.lines.isNotEmpty()) TextButton(follow) {
                        Text(if (following) tr("停止跟随", "Stop following") else tr("跟随位置", "Follow"))
                    }
                }
            } else Text(if (hike.failed) tr("暂时无法获取徒步信息", "Hiking info unavailable") else tr("仅共享位置", "Sharing location only"),
                color = muted(), fontSize = 13.sp)
            val outing = visitor.optJSONObject("outing")
            if (marker == null && outing != null && !outing.optBoolean("mine") && outing.optBoolean("visible")) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(outing.text("note"), Modifier.weight(1f), fontSize = 14.sp, maxLines = 2)
                    if (outing.optBoolean("invites")) TextButton({
                        val owner = Api.userId ?: return@TextButton
                        busy = true
                        scope.launch(AccountScope(owner)) {
                            try {
                                val token = Api.post("hiking/outings/contact/", JSONObject().put("id", outing.getString("id")))
                                val room = Api.post(CHAT + "direct/", JSONObject().put("contact_token", token.getString("token")))
                                direct(room.getString("room_id"))
                            } catch (e: CancellationException) { throw e }
                            catch (_: Exception) { context.message(tr("无法发起聊天", "Unable to start chat")) }
                            finally { busy = false }
                        }
                    }, enabled = !busy) { Text(tr("聊一聊", "Chat")) }
                }
            }
        }
    }
}
