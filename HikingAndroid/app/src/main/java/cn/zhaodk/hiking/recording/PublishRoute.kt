package cn.zhaodk.hiking.recording

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import cn.zhaodk.hiking.core.*
import java.security.MessageDigest
import java.util.*
import kotlin.math.roundToInt
import kotlinx.coroutines.*
import okhttp3.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.*

/** Preserve recorded gaps and date-line splits. Offsets measure only traveled edges. */
internal class PublicationPath(h: Hike) {
    private class Piece(val points: List<Fix>, val distances: DoubleArray)

    private val parts = mutableListOf<Piece>()
    val length: Double

    init {
        var distance = 0.0
        var segment: Int? = null
        var line = ArrayList<Fix>()
        var positions = ArrayList<Double>()
        fun flush() {
            if (line.size > 1) parts.add(Piece(line, positions.toDoubleArray()))
            line = ArrayList()
            positions = ArrayList()
        }
        for (sample in h.points) {
            val point = sample.fix
            require(point.valid)
            val prior = line.lastOrNull()
            if (prior != null) {
                if (segment != sample.segment || kotlin.math.abs(prior.lon - point.lon) > 180)
                    flush()
                else {
                    val step = prior.meters(point)
                    if (step == 0.0) continue
                    distance += step
                }
            }
            line.add(point)
            segment = sample.segment
            positions.add(distance)
        }
        flush()
        length = distance
    }

    fun cropped(start: Int, end: Int): List<List<Fix>> {
        require(start in 0..1_000_000 && end in 0..1_000_000)
        val low = start.toDouble()
        val high = length - end
        if (high <= low) return emptyList()
        return parts.mapNotNull { part ->
            val points = part.points
            val offsets = part.distances
            if (offsets.last() <= low || offsets.first() >= high) return@mapNotNull null
            val a = maxOf(offsets.first(), low)
            val b = minOf(offsets.last(), high)
            fun position(value: Double): Pair<Int, Fix> {
                val index = offsets.binarySearch(value)
                if (index >= 0) return index to points[index]
                val next = -index - 1
                val t = (value - offsets[next - 1]) / (offsets[next] - offsets[next - 1])
                val p = points[next - 1]
                val q = points[next]
                return next to Fix(p.lat + (q.lat - p.lat) * t, p.lon + (q.lon - p.lon) * t, 0)
            }
            val first = position(a)
            val last = position(b)
            buildList {
                add(first.second)
                val startIndex = if (offsets[first.first] == a) first.first + 1 else first.first
                for (i in startIndex until last.first) add(points[i])
                add(last.second)
            }
        }
    }
}

internal class PublicTrack(path: PublicationPath, trim: Int, trimEnd: Int) {
    constructor(h: Hike, trim: Int, trimEnd: Int = trim) : this(PublicationPath(h), trim, trimEnd)

    val lines = path.cropped(trim, trimEnd)
    val meters = maxOf(0.0, path.length - trim - trimEnd).roundToInt()

    fun geometry(limit: Int): JSONArray {
        val inside = lines.sumOf { it.size - 2 }
        require(2 * lines.size <= limit && meters > 0) { "公开轨迹过短或分段过多" }
        val room = limit - 2 * lines.size
        return JSONArray().apply {
            lines.forEach { line ->
                val n =
                    if (inside <= room) line.size
                    else 2 + (room.toLong() * (line.size - 2) / inside).toInt()
                put(
                    JSONArray().apply {
                        repeat(n) { i ->
                            val p = line[(i.toLong() * (line.size - 1) / (n - 1)).toInt()]
                            put(JSONArray().put(p.lon).put(p.lat))
                        }
                    }
                )
            }
        }
    }

    fun bbox(): JSONArray {
        val points = lines.flatten()
        return JSONArray(
            listOf(
                points.minOf { it.lon },
                points.minOf { it.lat },
                points.maxOf { it.lon },
                points.maxOf { it.lat },
            )
        )
    }
}

private class Asset(val path: String, val role: String, value: JSONObject) {
    val data = value.toString().toByteArray()
    val uid = UUID.randomUUID().toString()
    val sha =
        MessageDigest.getInstance("SHA-256").digest(data).joinToString("") { "%02x".format(it) }

    fun meta() =
        JSONObject().put("file_id", uid).put("path", path).put("sha256", sha).put("size", data.size)

    fun grant() =
        meta()
            .put(
                "content_md5",
                Base64.getEncoder().encodeToString(MessageDigest.getInstance("MD5").digest(data)),
            )
}

private val client = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false).build()

private suspend fun publish(
    h: Hike,
    revision: Long,
    title: String,
    trim: Int,
    trimEnd: Int,
    difficulty: String,
) =
    withContext(Dispatchers.IO + AccountScope(h.owner)) {
        val track = PublicTrack(h, trim, trimEnd)
        val rid = UUID.randomUUID().toString()
        val version = UUID.randomUUID().toString()
        val brief =
            JSONObject()
                .put("title", title)
                .put("difficulty", difficulty)
                .put("version_id", version)
                .put("version_no", 1)
                .put("description", "")
                .put("route_type", "point_to_point")
                .put("coverage", if (trim > 0 || trimEnd > 0) "partial" else "complete")
                .put("distance_m", track.meters)
                .put("waypoints", JSONArray())
                .put("photos", JSONArray())
                .put("elevation_profile", JSONArray())
        fun geo(max: Int) =
            JSONObject().put("type", "MultiLineString").put("coordinates", track.geometry(max))
        val summary = JSONObject(brief.toString()).put("id", rid).put("geometry", geo(2048))
        val parts =
            mutableListOf(
                Asset("track.geojson", "track", geo(12000)),
                Asset(
                    "waypoints.json",
                    "waypoints",
                    JSONObject()
                        .put("route_id", rid)
                        .put("version_no", 1)
                        .put("waypoints", JSONArray())
                        .put("photos", JSONArray()),
                ),
            )
        val manifest =
            JSONObject()
                .put("schema_version", 1)
                .put("route_id", rid)
                .put("version_id", version)
                .put("version_no", 1)
                .put("route", summary)
                .put("bbox", track.bbox())
                .put("total_bytes", parts.sumOf { it.data.size })
                .put(
                    "files",
                    JSONArray(parts.map { it.meta().put("role", it.role).put("required", true) }),
                )
        parts += Asset("offline/manifest.json", "manifest", manifest)
        val grants =
            Api.post(
                    "hiking/route-file-uploads/",
                    JSONObject()
                        .put("route_id", rid)
                        .put("version_id", version)
                        .put("files", JSONArray(parts.map { it.grant() })),
                )
                .getJSONArray("items")
        require(grants.length() == parts.size)
        val tokens = JSONArray()
        for (i in 0 until grants.length()) {
            ensureActive()
            val info = grants.getJSONObject(i)
            val asset = parts.single { it.uid == info.getString("file_id") }
            val headers = info.getJSONObject("headers")
            val mime = if (asset.role == "track") "application/geo+json" else "application/json"
            val put =
                Request.Builder()
                    .url(info.getString("url"))
                    .put(asset.data.toRequestBody(mime.toMediaType()))
                    .apply { headers.keys().forEach { header(it, headers.getString(it)) } }
                    .build()
            require(put.isHttps)
            client.newCall(put).execute().use { require(it.isSuccessful) }
            tokens.put(info.getString("token"))
        }
        val packet =
            brief
                .put("route_id", rid)
                .put("activity_id", h.id)
                .put("source_revision", revision)
                .put("segments", track.geometry(2048))
                .put("trim_start_m", trim)
                .put("trim_end_m", trimEnd)
                .put("files", tokens)
        Api.post("hiking/route-publications/", packet, version)
    }

@Composable
internal fun RouteVisibility(h: Hike, revision: Long) {
    if (h.points.size < 2 || h.imported) return
    val ctx = LocalContext.current
    val key = remember(h.owner, h.id) { "trim." + receiptKey(h.owner, h.id) }
    val path = remember(h.points) { PublicationPath(h) }
    if (path.length <= 0.0) return
    val initial = minOf(200, (path.length * .20).toInt())
    var trimEnd by
        rememberSaveable(key) { mutableIntStateOf(ctx.receipts().getInt("$key.end", initial)) }
    var edit by rememberSaveable(key) { mutableStateOf(false) }
    var route by remember(h.id) { mutableStateOf<JSONObject?>(null) }
    var ready by remember { mutableStateOf(false) }
    var show by remember { mutableStateOf(false) }
    var trim by
        rememberSaveable(key) { mutableIntStateOf(ctx.receipts().getInt("$key.start", initial)) }
    var difficulty by remember { mutableIntStateOf(1) }
    var title by remember { mutableStateOf("") }
    var error by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    suspend fun reload() {
        ready = false
        runCatching {
                Api.get("hiking/me/routes/?activity_id=${h.id}")
                    .getJSONArray("items")
                    .optJSONObject(0)
            }
            .onSuccess {
                route = it
                ready = true
            }
            .onFailure { error = "未能确认公开状态" }
    }
    LaunchedEffect(h.id, revision) { if (revision > 0) reload() }
    val current = route
    if (current == null && (ready || revision <= 0)) {
        TextButton({ edit = true }, enabled = !busy) {
            Text(
                if (trim + trimEnd > 0) tr("已裁剪 · 修改", "Trimmed · Edit")
                else tr("隐私裁剪", "Trim for privacy")
            )
        }
        if (edit)
            PublicationPrivacy(path, trim, trimEnd, { edit = false }) { start, end ->
                trim = start
                trimEnd = end
                ctx.receipts().edit().putInt("$key.start", start).putInt("$key.end", end).apply()
                edit = false
            }
    }
    if (revision <= 0 || edit) return
    val published = current?.optString("status") == "published"
    val verb = if (published) "设为私有" else if (current != null) "恢复公开" else "发布为公开线路"
    TextButton({ if (ready) show = true else scope.launch { reload() } }, enabled = !busy) {
        Text(if (!ready) "刷新公开状态" else if (busy) "处理中…" else verb)
    }
    if (error != "") Text(error, color = MaterialTheme.colorScheme.error)
    if (show)
        AlertDialog(
            { show = false },
            title = { Text(verb) },
            text = {
                Column(
                    Modifier.verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    if (current == null) {
                        Text("仅发布裁剪后的路径和标题，照片与标记仍为私有。其他人可查看和下载该线路。")
                        OutlinedTextField(
                            title,
                            { title = it.take(120) },
                            singleLine = true,
                            label = { Text("线路名称") },
                        )
                        PublicationPreview(path, trim, trimEnd, 160, false)
                        TextButton({ edit = true }) { Text("起点隐藏 $trim 米 · 终点隐藏 $trimEnd 米，修改") }
                        Row {
                            listOf("简单", "适中", "困难", "专业").forEachIndexed { i, s ->
                                FilterChip(i == difficulty, { difficulty = i }, { Text(s) })
                            }
                        }
                    } else
                        Text(
                            if (published) "确认后停止新增公开浏览和下载，已下载副本无法收回。"
                            else "恢复上次发布的版本，不包含后续添加的私人内容。"
                        )
                }
            },
            confirmButton = {
                TextButton(
                    {
                        show = false
                        busy = true
                        error = ""
                        scope.launch {
                            try {
                                if (current == null)
                                    publish(
                                        h,
                                        revision,
                                        title.trim(),
                                        trim,
                                        trimEnd,
                                        listOf("easy", "moderate", "hard", "expert")[difficulty],
                                    )
                                else
                                    withContext(AccountScope(h.owner)) {
                                        Api.post(
                                            "hiking/routes/${current.getString("id")}/visibility/",
                                            JSONObject()
                                                .put("activity_id", h.id)
                                                .put(
                                                    "expected_version_id",
                                                    current.getString("version_id"),
                                                )
                                                .put(
                                                    "visibility",
                                                    if (published) "private" else "public",
                                                ),
                                        )
                                    }
                            } catch (e: Exception) {
                                error =
                                    if (e is IllegalArgumentException) "请检查轨迹长度和裁剪范围"
                                    else "操作未确认，请刷新公开状态"
                            } finally {
                                busy = false
                                reload()
                            }
                        }
                    },
                    enabled =
                        current != null ||
                            (title.isNotBlank() && path.length - trim - trimEnd >= 1.0),
                ) {
                    Text(verb)
                }
            },
            dismissButton = { TextButton({ show = false }) { Text("取消") } },
        )
}
