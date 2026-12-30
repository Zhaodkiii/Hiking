package cn.zhaodk.hiking.recording

import android.content.Context
import android.graphics.BitmapFactory
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.work.*
import cn.zhaodk.hiking.PageBar
import cn.zhaodk.hiking.core.*
import java.io.*
import java.security.MessageDigest
import java.time.*
import java.util.*
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.*
import okhttp3.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.asRequestBody
import okio.BufferedSink
import org.json.*

private const val root = "hiking/"

private fun stable(key: String) = UUID.nameUUIDFromBytes(key.toByteArray()).toString()

internal fun receiptKey(owner: String, id: String) = stable(Api.baseUrl + "|" + owner + "|" + id)

internal fun Context.receipts() = getSharedPreferences("hike-receipts", 0)

private fun wifiPhotoKey(owner: String) = "wifi." + receiptKey(owner, "photos")

internal fun Context.wifiPhotosOnly(owner: String): Boolean =
    receipts().getBoolean(wifiPhotoKey(owner), false)

internal fun Context.setWifiPhotosOnly(owner: String, enabled: Boolean) {
    require(owner == Api.userId && !Api.guest)
    receipts().edit().putBoolean(wifiPhotoKey(owner), enabled).apply()
}

private class AwaitingPhotoNetwork : IOException("等待 Wi-Fi")

private fun Context.photoNetwork(): Network? {
    val manager = getSystemService(ConnectivityManager::class.java) ?: return null
    val active = manager.activeNetwork ?: return null
    val caps = manager.getNetworkCapabilities(active) ?: return null
    return active.takeIf {
        !caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) &&
            (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))
    }
}

private val oss =
    OkHttpClient.Builder()
        .followRedirects(false)
        .followSslRedirects(false)
        .readTimeout(60, TimeUnit.SECONDS)
        .writeTimeout(90, TimeUnit.SECONDS)
        .build()

private fun JSONObject.items(field: String): List<JSONObject> {
    val list = optJSONArray(field) ?: return emptyList()
    return List(list.length()) { list.getJSONObject(it) }
}

private fun JSONObject.nonNull(name: String) = if (isNull(name)) null else getString(name)

private fun File.hash(algo: String): ByteArray {
    val digest = MessageDigest.getInstance(algo)
    val buffer = ByteArray(65536)
    inputStream().use { input ->
        while (true) {
            val n = input.read(buffer)
            if (n < 0) break
            digest.update(buffer, 0, n)
        }
    }
    return digest.digest()
}

private fun File.sha() = hash("SHA-256").joinToString("") { "%02x".format(it) }

private suspend fun upload(
    ctx: Context,
    owner: String,
    id: String,
    file: File,
    track: Boolean,
): String {
    val wirelessOnly = !track && ctx.wifiPhotosOnly(owner)
    val network = if (wirelessOnly) ctx.photoNetwork() ?: throw AwaitingPhotoNetwork() else null
    val sha = file.sha()
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    if (!track) BitmapFactory.decodeFile(file.absolutePath, bounds)
    val mime = if (track) "application/gzip" else requireNotNull(bounds.outMimeType)
    val request =
        JSONObject()
            .put("activity_id", id)
            .put("client_file_uuid", stable("$id:$sha"))
            .put("purpose", if (track) "activity_track" else "activity_photo")
            .put("mime_type", mime)
            .put("size_bytes", file.length())
            .put("sha256", sha)
            .put("content_md5", Base64.getEncoder().encodeToString(file.hash("MD5")))
    if (!track) request.put("width", bounds.outWidth).put("height", bounds.outHeight)
    val grant = Api.post(root + "uploads/", request)
    if (grant.optString("state") == "ready") return grant.getString("file_id")
    val headers = grant.getJSONObject("headers")
    // Bind DNS and the PUT socket to the approved transport. A Wi-Fi loss cannot silently
    // re-route the photo through the system default cellular interface.
    val client =
        if (network == null) oss
        else
            oss.newBuilder()
                .socketFactory(network.socketFactory)
                .dns(
                    object : Dns {
                        override fun lookup(hostname: String) =
                            network.getAllByName(hostname).toList()
                    }
                )
                .retryOnConnectionFailure(false)
                .build()
    val job = currentCoroutineContext().job
    val body =
        if (track) file.asRequestBody(mime.toMediaType())
        else
            object : RequestBody() {
                override fun contentType() = mime.toMediaType()

                override fun contentLength() = file.length()

                override fun writeTo(sink: BufferedSink) {
                    file.inputStream().use { input ->
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            job.ensureActive()
                            if (Api.userId != owner || Api.guest) throw IOException("账号已切换")
                            if (network == null && ctx.wifiPhotosOnly(owner))
                                throw AwaitingPhotoNetwork()
                            val size = input.read(buffer)
                            if (size < 0) break
                            sink.write(buffer, 0, size)
                        }
                    }
                }
            }
    val put =
        Request.Builder()
            .url(grant.getString("url"))
            .put(body)
            .apply { headers.keys().forEach { header(it, headers.getString(it)) } }
            .build()
    require(put.isHttps)
    client.newCall(put).execute().use {
        if (
            !it.isSuccessful &&
                !(it.code == 409 && it.body?.string()?.contains("FileAlreadyExists") == true)
        )
            throw IOException("上传失败 ${it.code}")
    }
    val complete = Api.post(root + "uploads/${grant.getString("upload_id")}/complete/")
    require(complete.getString("sha256") == sha)
    return complete.getString("file_id")
}

internal fun snapshot(
    h: Hike,
    track: String?,
    photos: Map<String, String>,
    base: JSONObject? = null,
): JSONObject {
    val oldMarkers = base?.items("waypoints")?.associateBy { it.getString("waypoint_id") }.orEmpty()
    val oldPhotos =
        base?.items("attachments")?.associateBy { it.getString("attachment_id") }.orEmpty()
    val markers = JSONArray()
    val attachments = JSONArray()
    val markerIds = JSONArray()
    val attachmentIds = JSONArray()
    val albumIds = JSONArray()
    var albumOrder = 0
    h.marks.forEachIndexed { i, m ->
        val located = m.lat != null && m.lon != null
        if (located) {
            markers.put(
                JSONObject()
                    .put("waypoint_id", m.id)
                    .put("object_revision", oldMarkers[m.id]?.optLong("object_revision") ?: 0)
                    .put("category", m.category)
                    .put("geometry_kind", "point")
                    .put("name", m.title)
                    .put("description", m.note)
                    .put("lon", m.lon)
                    .put("lat", m.lat)
                    .put("location_source", "recorded")
                    .put("observed_at", m.time.stamp())
                    .put("sequence", i)
            )
            markerIds.put(m.id)
        }
        m.photos.forEachIndexed { index, path ->
            val shot = m.capture(index)
            val file = photos.getValue(path)
            val photoId = stable("${m.id}:$index:$file")
            val album = m.albumEntry
            val inReview = album && h.review != null && albumIds.length() < 100
            if (inReview) albumIds.put(photoId)
            val metadata =
                JSONObject()
                    .put("attachment_id", photoId)
                    .put("file_id", file)
                    .put("object_revision", oldPhotos[photoId]?.optLong("object_revision") ?: 0)
                    .put(
                        "role",
                        if (located) "waypoint_photo"
                        else if (inReview) "review_photo" else "activity_photo",
                    )
                    .put("captured_at", shot.time.stamp())
                    .put("sort_order", if (album) albumOrder++ else index)
            if (located) metadata.put("waypoint_id", m.id)
            if (track != null && shot.segment != null && shot.offsetMm != null)
                metadata
                    .put("segment_id", "segment-${shot.segment}")
                    .put("offset_mm", shot.offsetMm)
            attachments.put(metadata)
            attachmentIds.put(photoId)
        }
    }
    val revision =
        JSONObject()
            .put("base_revision", base?.optLong("server_revision") ?: 0)
            .put("status", "finished")
            .put("started_at", h.start.stamp())
            .put("ended_at", requireNotNull(h.end).stamp())
            .put("active_s", h.activeMs / 1000.0)
            .put("elapsed_s", h.elapsedMs / 1000.0)
            .put("moving_s", h.totals.moving.coerceIn(0.0, h.activeMs / 1000.0))
            .put("distance_m", h.totals.meters)
            .put("stats_algorithm_version", "android-1")
            .put("events_complete", false)
            .put("track_file_id", track)
            .put("waypoint_ids", markerIds)
            .put("attachment_ids", attachmentIds)
    h.review?.let {
        val review = JSONObject(it).put("photo_attachment_ids", albumIds)
        if (albumIds.length() == 0) review.remove("cover_attachment_id")
        else review.put("cover_attachment_id", albumIds.getString(0))
        revision.put("review", review)
    }
    if (h.totals.hasElevation)
        revision.put("ascent_m", h.totals.ascent).put("descent_m", h.totals.descent)
    if (track != null && h.points.isNotEmpty())
        revision.put(
            "track_endpoints",
            JSONArray().apply {
                listOf(h.points.first().fix, h.points.last().fix).forEach {
                    put(JSONArray().put(it.lon).put(it.lat))
                }
            },
        )
    val request =
        JSONObject()
            .put("revision", revision)
            .put("waypoints", markers)
            .put("attachments", attachments)
    if (base == null)
        request.put(
            "shell",
            JSONObject()
                .put("started_at", h.start.stamp())
                .put("activity_type", h.activity)
                .put("plan_uuid", h.planId),
        )
    revision.put("snapshot_id", stable(h.id + request.toString()))
    return request
}

private fun autoKey(owner: String) = "auto." + receiptKey(owner, "activities")

internal fun Context.backupSince(owner: String) = receipts().getLong(autoKey(owner), 0)

internal fun Context.enableBackup(owner: String, enable: Boolean) {
    require(owner == Api.userId && !Api.guest)
    receipts()
        .edit()
        .putLong(autoKey(owner), if (enable) System.currentTimeMillis() else 0L)
        .apply()
    if (!enable) WorkManager.getInstance(this).cancelAllWorkByTag(autoKey(owner))
}

internal fun Context.enqueueBackup(hike: Hike, automatic: Boolean) {
    if (!hike.complete || hike.owner.isBlank() || hike.owner != Api.userId || Api.guest) return
    val since = backupSince(hike.owner)
    if (automatic && (since <= 0L || hike.start < since || hike.imported)) return
    val key = receiptKey(hike.owner, hike.id)
    if (receipts().getBoolean("imported.$key", false)) return
    val work =
        OneTimeWorkRequestBuilder<BackupWorker>()
            .setInputData(
                workDataOf(
                    "owner" to hike.owner,
                    "id" to hike.id,
                    "server" to Api.baseUrl,
                    "auto" to if (automatic) since else 0L,
                )
            )
            .setBackoffCriteria(BackoffPolicy.LINEAR, 15, TimeUnit.SECONDS)
            .addTag(receiptKey(hike.owner, "jobs"))
            .addTag("queued:" + System.currentTimeMillis())
            .apply { if (automatic) addTag(autoKey(hike.owner)) }
            .setConstraints(
                Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
            )
            .build()
    WorkManager.getInstance(this)
        .enqueueUniqueWork(
            key,
            if (automatic) ExistingWorkPolicy.APPEND_OR_REPLACE else ExistingWorkPolicy.KEEP,
            work,
        )
}

internal fun Context.backupJobs(owner: String) =
    WorkManager.getInstance(this).getWorkInfosByTagFlow(receiptKey(owner, "jobs"))

class BackupWorker(ctx: Context, params: WorkerParameters) : CoroutineWorker(ctx, params) {
    override suspend fun doWork(): Result {
        val id = inputData.getString("id") ?: return Result.failure()
        val owner = inputData.getString("owner") ?: return Result.failure()
        if (inputData.getString("server") != Api.baseUrl || Api.userId != owner || Api.guest)
            return Result.failure()
        val ctx = applicationContext
        val auto = inputData.getLong("auto", 0L)
        if (auto != 0L && auto != ctx.backupSince(owner)) return Result.failure()
        val key = receiptKey(owner, id)
        val temp = File(ctx.cacheDir, "backup-$key-${this.id}.gz")
        return try {
            withContext(Dispatchers.IO + AccountScope(owner)) {
                val h = Store.get(ctx).load(id, owner) ?: return@withContext Result.failure()
                require(h.complete)
                // This endpoint commits the activity and its attachments atomically. Avoid
                // re-uploading the same track on every retry while waiting for photo transport.
                if (
                    h.marks.any { it.photos.isNotEmpty() } &&
                        ctx.wifiPhotosOnly(owner) &&
                        ctx.photoNetwork() == null
                )
                    throw AwaitingPhotoNetwork()
                val rev = ctx.receipts().getLong(key, 0)
                val base = if (rev > 0) Api.get(root + "activities/$id/revisions/$rev/") else null
                // Never flatten a restored iOS review, hidden attachment, or segment range.
                if (
                    base != null &&
                        (base.items("waypoints").any { it.optString("geometry_kind") != "point" } ||
                            ctx.receipts().getBoolean("imported.$key", false))
                )
                    return@withContext Result.failure(workDataOf("error" to "已保留原始云端版本，暂不支持覆盖此记录"))
                val track =
                    if (h.points.isEmpty()) null
                    else {
                        TrackFiles.gzip(h, temp)
                        upload(ctx, owner, id, temp, true)
                    }
                val photos =
                    h.marks
                        .flatMap { it.photos }
                        .distinct()
                        .associateWith { upload(ctx, owner, id, File(it), false) }
                val body = snapshot(h, track, photos, base)
                val snapshot = body.getJSONObject("revision").getString("snapshot_id")
                ensureActive()
                val result = Api.put(root + "activities/$id/snapshots/$snapshot/", body, snapshot)
                require(
                    result.getString("activity_id").equals(id, true) &&
                        result.getString("snapshot_id").equals(snapshot, true)
                )
                check(
                    ctx.receipts().edit().putLong(key, result.getLong("server_revision")).commit()
                )
                Result.success()
            }
        } catch (e: AwaitingPhotoNetwork) {
            Result.retry()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if (
                e is IOException &&
                    (e !is ApiError || e.status >= 500 || e.status == 429) &&
                    runAttemptCount < 5
            )
                Result.retry()
            else
                Result.failure(
                    workDataOf(
                        "error" to
                            if (e is ApiError && e.status == 409) "云端已有更新，未覆盖" else "备份未完成，点此重试"
                    )
                )
        } finally {
            temp.delete()
        }
    }
}

@Composable
internal fun CloudActions(hike: Hike) {
    if (!hike.complete) return
    if (hike.owner.isBlank() || hike.owner != Api.userId || Api.guest) {
        RouteVisibility(hike, 0)
        return
    }
    val ctx = LocalContext.current
    val manager = remember { WorkManager.getInstance(ctx) }
    val key = receiptKey(hike.owner, hike.id)
    val flow = remember(key) { manager.getWorkInfosForUniqueWorkFlow(key) }
    val jobs by flow.collectAsState(initial = emptyList())
    val job =
        jobs.firstOrNull { !it.state.isFinished }
            ?: jobs.maxByOrNull { info ->
                info.tags.firstOrNull { it.startsWith("queued:") }.orEmpty()
            }
    val busy = jobs.any { !it.state.isFinished }
    val rev = ctx.receipts().getLong(key, 0)
    val restored = ctx.receipts().getBoolean("imported.$key", false)
    val label =
        when {
            busy &&
                hike.marks.any { it.photos.isNotEmpty() } &&
                ctx.wifiPhotosOnly(hike.owner) &&
                ctx.photoNetwork() == null -> "等待 Wi-Fi"
            busy -> if (job?.state == WorkInfo.State.RUNNING) "正在备份" else "等待网络或重试"
            job?.state == WorkInfo.State.FAILED ->
                job.outputData.getString("error") ?: "备份失败，请重新登录后重试"
            restored -> "来自云端 · 版本 $rev"
            rev > 0 -> "已备份 · 版本 $rev，点此再次同步"
            else -> "备份到云端 · 仅自己可见"
        }
    var confirm by remember { mutableStateOf(false) }
    TextButton({ confirm = true }, enabled = !busy && !restored) { Text(label) }
    RouteVisibility(hike, rev)
    if (confirm)
        AlertDialog(
            { confirm = false },
            title = { Text("备份这条活动？") },
            text = { Text("上传完整轨迹、标记及照片到当前账号。活动不会自动公开。") },
            confirmButton = {
                TextButton({
                    confirm = false
                    ctx.enqueueBackup(hike, false)
                }) {
                    Text("确认备份")
                }
            },
            dismissButton = { TextButton({ confirm = false }) { Text("取消") } },
        )
}

private suspend fun restoreActivity(ctx: Context, id: String, owner: String) =
    withContext(Dispatchers.IO + AccountScope(owner)) {
        val store = Store.get(ctx)
        require(store.load(id, owner) == null) { "本机已有这条活动，未覆盖" }
        val d = Api.get(root + "activities/$id/")
        require(d.getString("status") == "finished" && d.getString("activity_id") == id)
        val rev = d.getLong("server_revision")
        val files = d.getJSONArray("file_ids")
        val track = d.nonNull("track_file_id")
        val downloaded = mutableMapOf<String, File>()
        var saved = false
        try {
            (0 until files.length())
                .map { files.getString(it) }
                .chunked(50)
                .forEach { ids ->
                    val links =
                        Api.post(
                            root + "file-links/",
                            JSONObject()
                                .put("activity_id", id)
                                .put("server_revision", rev)
                                .put("file_ids", JSONArray(ids)),
                        )
                    for (link in links.items("files")) {
                        ensureActive()
                        val fileId = link.getString("file_id")
                        require(fileId in ids)
                        val length = link.getLong("size")
                        require(length in 1..(128L shl 20))
                        val request = Request.Builder().url(link.getString("url")).build()
                        require(request.isHttps)
                        val file =
                            if (fileId == track) File.createTempFile("track-", ".gz", ctx.cacheDir)
                            else
                                File.createTempFile(
                                    "restored-",
                                    ".img",
                                    File(ctx.filesDir, "hiking-photos").apply { mkdirs() },
                                )
                        downloaded[fileId] = file
                        oss.newCall(request).execute().use { res ->
                            check(res.isSuccessful)
                            val input = requireNotNull(res.body).byteStream()
                            file.outputStream().use { out ->
                                val buffer = ByteArray(65536)
                                var size = 0L
                                while (true) {
                                    val n = input.read(buffer)
                                    if (n < 0) break
                                    size += n
                                    require(size <= length)
                                    out.write(buffer, 0, n)
                                }
                                require(size == length)
                            }
                        }
                        require(file.sha() == link.getString("sha256"))
                    }
                }
            val points =
                track
                    ?.let { TrackFiles.restore(downloaded.getValue(it).inputStream(), id) }
                    .orEmpty()
            val photos = d.items("attachments").sortedBy { it.optInt("sort_order") }
            fun time(key: String) = Instant.parse(d.getString(key)).toEpochMilli()
            val start = time("started_at")
            fun capture(p: JSONObject) =
                ShotCapture(
                    p.nonNull("captured_at")?.let { Instant.parse(it).toEpochMilli() } ?: start,
                    p.nonNull("segment_id")?.removePrefix("segment-")?.toIntOrNull(),
                    if (p.isNull("offset_mm")) null else p.getLong("offset_mm"),
                )
            val marks =
                d.items("waypoints").map { w ->
                    val marker = w.getString("waypoint_id")
                    val related = photos.filter { it.nonNull("waypoint_id") == marker }
                    Mark(
                        marker,
                        w.optString("name"),
                        w.nonNull("description").orEmpty(),
                        w.getString("category"),
                        w.nonNull("observed_at")?.let { Instant.parse(it).toEpochMilli() } ?: start,
                        w.getDouble("lat"),
                        w.getDouble("lon"),
                        related.map { downloaded.getValue(it.getString("file_id")).absolutePath },
                        captures = related.map(::capture),
                    )
                } +
                    photos
                        .filter { it.isNull("waypoint_id") }
                        .sortedByDescending {
                            it.nonNull("attachment_id") ==
                                d.optJSONObject("review")?.nonNull("cover_attachment_id")
                        }
                        .map { p ->
                            Mark(
                                p.getString("attachment_id"),
                                "照片",
                                time =
                                    p.nonNull("captured_at")?.let {
                                        Instant.parse(it).toEpochMilli()
                                    } ?: start,
                                photos =
                                    listOf(
                                        downloaded.getValue(p.getString("file_id")).absolutePath
                                    ),
                                captures = listOf(capture(p)),
                            )
                        }
            val h =
                Hike(
                    id,
                    owner,
                    d.optString("activity_type", "徒步"),
                    start,
                    time("ended_at"),
                    (d.getDouble("active_s") * 1000).toLong(),
                    Totals(
                        d.getDouble("distance_m"),
                        d.optDouble("ascent_m", 0.0),
                        d.optDouble("descent_m", 0.0),
                        d.optDouble("moving_s", 0.0),
                        !d.isNull("ascent_m"),
                    ),
                    points,
                    marks,
                    planId = d.nonNull("plan_uuid"),
                    review = d.nonNull("review"),
                )
            ensureActive()
            check(Api.userId == owner)
            synchronized(store) {
                require(store.load(id, owner) == null)
                store.save(h)
            }
            saved = true
            val key = receiptKey(owner, id)
            ctx.receipts().edit().putLong(key, rev).putBoolean("imported.$key", true).apply()
        } finally {
            downloaded.forEach { (key, file) -> if (!saved || key == track) file.delete() }
        }
    }

@Composable
fun CloudHistory(back: () -> Unit) {
    val ctx = LocalContext.current
    val owner = Api.userId
    val scope = rememberCoroutineScope()
    var activities by remember { mutableStateOf(listOf<JSONObject>()) }
    var cursor by remember { mutableStateOf("") }
    var message by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    fun run(block: suspend () -> Unit) {
        if (busy) return
        busy = true
        message = ""
        scope.launch {
            try {
                block()
            } catch (e: Exception) {
                message = if (e.message == "本机已有这条活动，未覆盖") e.message!! else "未能完成操作，请检查账号和网络"
            } finally {
                busy = false
            }
        }
    }
    fun load() = run {
        val d = Api.get(root + "activities/?limit=50" + cursor)
        activities += d.items("items").filter { it.optString("status") == "finished" }
        cursor =
            d.nonNull("next_page_token")
                ?.let {
                    "&snapshot_cursor=${d.getLong("snapshot_cursor")}&page_token=" +
                        java.net.URLEncoder.encode(it, "UTF-8")
                }
                .orEmpty()
    }
    LaunchedEffect(owner) { if (owner != null && !Api.guest) load() else message = "请先登录正式账号" }
    Column(Modifier.fillMaxSize().navigationBarsPadding()) {
        PageBar("云端记录与恢复", back)
        if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        if (message != "") Text(message, Modifier.padding(18.dp))
        if (!busy && activities.isEmpty() && owner != null && !Api.guest)
            TextButton({ load() }) { Text("刷新云端活动") }
        LazyColumn {
            items(activities) { item ->
                ListItem(
                    {
                        Text(
                            item.getString("started_at").take(10) +
                                " · " +
                                item.optString("activity_type")
                        )
                    },
                    supportingContent = {
                        Text("%.2f km".format(item.optDouble("distance_m", 0.0) / 1000))
                    },
                    trailingContent = {
                        TextButton(
                            {
                                run {
                                    restoreActivity(
                                        ctx,
                                        item.getString("activity_id"),
                                        requireNotNull(owner),
                                    )
                                    message = "已恢复到路线与活动"
                                }
                            },
                            enabled = !busy,
                        ) {
                            Text("恢复")
                        }
                    },
                )
            }
            if (cursor != "") item { TextButton({ load() }) { Text("加载更多") } }
        }
    }
}
