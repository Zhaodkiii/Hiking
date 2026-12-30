package cn.zhaodk.hiking.social

import android.content.Context
import android.net.Uri
import android.util.AtomicFile
import androidx.work.*
import cn.zhaodk.hiking.core.AccountScope
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.ApiError
import java.io.File
import java.io.IOException
import java.util.Base64
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject

private const val lifetime = 24L * 3600 * 1000
private const val chunkBytes = 192 * 1024
private val serialization = Array(32) { Any() }
// Only one operation may submit or retract a command in this conversation at once.
private val conversationLocks = Array(64) { Mutex() }

internal fun deliveryScope(room: JSONObject) =
    obj(
        "room_id" to room.getString("room_id"),
        "visibility_revision" to room.getInt("visibility_revision"),
        "membership_epoch" to room.optJSONObject("team")?.getLong("membership_epoch"),
        "itinerary_revision" to room.optJSONObject("team")?.getLong("itinerary_revision"),
    )

internal fun canDeliver(snapshot: JSONObject, current: JSONObject, images: Int): Boolean {
    val caps = current.options("capabilities")
    if ("send" !in caps || "text" !in caps) return false
    if (
        images > 0 &&
            ("image" !in caps ||
                images > (current.optJSONObject("limits")?.optInt("photos_per_send", 1) ?: 1))
    )
        return false
    val live = deliveryScope(current)
    return listOf("room_id", "visibility_revision", "membership_epoch", "itinerary_revision").all {
        snapshot.str(it) == live.str(it)
    }
}

internal fun retryDelivery(error: Throwable): Boolean =
    when (error) {
        is ApiError -> error.status >= 500 || error.status == 408 || error.status == 429
        is IOException -> true
        else -> false
    }

internal fun outboxKey(server: String, owner: String, room: String) =
    UUID.nameUUIDFromBytes("chat-outbox/$server/$owner/$room".toByteArray()).toString()

// WorkManager only sees opaque file identifiers. The command and stripped JPEG chunks
// are authenticated separately, so recovery never needs a signed URL or gallery URI.
private class Slot(root: File, val key: String, val id: String) {
    init {
        require(validId(key) && validId(id))
    }

    val directory = File(File(root, key), id)
    val name = "chat.$key.$id"
    private val lock = serialization[Math.floorMod(id.hashCode(), serialization.size)]

    fun present() = File(directory, "job").exists()

    fun create() {
        check(directory.mkdirs())
    }

    private fun file(part: String) = AtomicFile(File(directory, part))

    private fun write(part: String, data: JSONObject) =
        synchronized(lock) {
            check(directory.isDirectory)
            val bytes = Api.encodeCache(data, "$name.$part")
            val output = file(part)
            val stream = output.startWrite()
            try {
                stream.write(bytes)
                output.finishWrite(stream)
            } catch (e: Exception) {
                output.failWrite(stream)
                throw e
            }
        }

    private fun read(part: String): JSONObject =
        synchronized(lock) { Api.decodeCache(file(part).readFully(), "$name.$part") }

    fun read() = read("job")

    fun save(data: JSONObject) = write("job", data)

    fun discard() = synchronized(lock) { directory.deleteRecursively() }

    fun cancelled() = File(directory, "cancel").isFile

    fun cancel() {
        if (directory.isDirectory) File(directory, "cancel").createNewFile()
    }

    fun storePhoto(index: Int, bytes: ByteArray) {
        require(bytes.size in 1..8 * 1024 * 1024)
        for (start in bytes.indices step chunkBytes) {
            val slice = bytes.copyOfRange(start, minOf(bytes.size, start + chunkBytes))
            write("$index-$start", obj("jpeg" to Base64.getEncoder().encodeToString(slice)))
        }
    }

    fun loadPhoto(index: Int, size: Int): ByteArray {
        require(size in 1..8 * 1024 * 1024)
        val bytes = ByteArray(size)
        for (start in bytes.indices step chunkBytes) {
            val chunk = Base64.getDecoder().decode(read("$index-$start").getString("jpeg"))
            require(chunk.size == minOf(chunkBytes, size - start))
            chunk.copyInto(bytes, start)
        }
        return bytes
    }
}

internal class ChatOutbox(context: Context, private val owner: String, private val roomId: String) {
    private val app = context.applicationContext
    private val manager = WorkManager.getInstance(app)
    private val root = File(app.noBackupFilesDir, "chat-outbox")
    private val key = outboxKey(Api.baseUrl, owner, roomId)
    private val tag = "outbox.$key"

    private val localChanges = MutableStateFlow(0L)

    private fun slot(id: String) = Slot(root, key, id)

    private fun schedule(job: Slot, replace: Boolean = false) {
        if (owner != Api.userId || Api.guest) return
        val request =
            OneTimeWorkRequestBuilder<ChatDeliveryWorker>()
                .setInputData(workDataOf("slot" to key, "client" to job.id))
                .setConstraints(
                    Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build()
                )
                .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 10, TimeUnit.SECONDS)
                .addTag(tag)
                .build()
        manager.enqueueUniqueWork(
            job.name,
            if (replace) ExistingWorkPolicy.REPLACE else ExistingWorkPolicy.KEEP,
            request,
        )
        localChanges.update { it + 1 }
    }

    private fun list() =
        File(root, key).listFiles().orEmpty().filter { validId(it.name) }.map { slot(it.name) }

    suspend fun resume() =
        withContext(Dispatchers.IO) {
            if (owner != Api.userId || Api.guest) return@withContext
            val now = System.currentTimeMillis()
            list().forEach { job ->
                if (!job.present()) {
                    if (now - job.directory.lastModified() > 3600000) job.discard()
                } else {
                    val data = runCatching { job.read() }.getOrNull() ?: return@forEach
                    if (now - data.optLong("created") > lifetime) job.discard()
                    else if (data.str("phase") !in setOf("failed", "rejected")) schedule(job)
                }
            }
        }

    // A manifest becomes visible only after every JPEG chunk has reached disk.
    suspend fun enqueue(
        room: JSONObject,
        text: String,
        replyId: String?,
        images: List<Uri>,
        high: Boolean = false,
    ) =
        withContext(Dispatchers.IO) {
            require(owner == Api.userId && !Api.guest && roomId == room.getString("room_id"))
            require(text.isNotBlank() || images.isNotEmpty())
            val snapshot = deliveryScope(room)
            require(canDeliver(snapshot, room, images.size)) { "会话已变化，请刷新后再发送" }
            check(list().size < 32) { "待发送消息过多，请先处理发送失败的消息" }
            val job = slot(uuid())
            job.create()
            try {
                val parts = JSONArray()
                images.forEachIndexed { index, uri ->
                    ensureActive()
                    val (body, bytes) = prepareChatImage(app, uri, high)
                    job.storePhoto(index, bytes)
                    parts.put(obj("input" to body))
                }
                ensureActive()
                require(Api.userId == owner && !Api.guest)
                job.save(
                    obj(
                        "scope" to snapshot,
                        "client" to job.id,
                        "created" to System.currentTimeMillis(),
                        "destination" to (room.str("type") == "destination"),
                        "text" to text.trim(),
                        "reply" to replyId,
                        "parts" to parts,
                        "phase" to "queued",
                    )
                )
            } catch (e: Exception) {
                job.discard()
                throw e
            }
            schedule(job)
        }

    fun watch(): Flow<List<JSONObject>> =
        manager
            .getWorkInfosByTagFlow(tag)
            .onStart { emit(emptyList()) }
            .combine(localChanges) { _, _ ->
                withContext(Dispatchers.IO) {
                    if (owner != Api.userId) return@withContext emptyList()
                    list()
                        .mapNotNull { job -> runCatching { job.read() }.getOrNull() }
                        .sortedByDescending { it.optLong("created") }
                }
            }
            .distinctUntilChangedBy { rows -> rows.map { it.toString() } }

    suspend fun retry(id: String) =
        withContext(Dispatchers.IO) {
            val job = slot(id)
            val data = job.read()
            if (data.str("phase") == "failed") {
                job.save(data.put("phase", "queued").put("error", ""))
                schedule(job, true)
            }
        }

    suspend fun cancel(id: String) =
        withContext(Dispatchers.IO) {
            val job = slot(id)
            if (!job.present()) return@withContext
            val data = job.read()
            if (
                data.str("phase") == "rejected" ||
                    (!data.optBoolean("submitted") &&
                        data.rows("parts").none { it.has("media_id") })
            ) {
                // The immutable submit marker is written before network submission.
                // Running jobs still need receipt reconciliation.
                val running =
                    manager.getWorkInfosForUniqueWork(job.name).get().any {
                        it.state == WorkInfo.State.RUNNING
                    }
                if (!running) {
                    manager.cancelUniqueWork(job.name).result.get()
                    job.discard()
                    localChanges.update { it + 1 }
                    return@withContext
                }
            }
            job.cancel()
            schedule(job, true)
        }
}

class ChatDeliveryWorker(context: Context, params: WorkerParameters) :
    CoroutineWorker(context, params) {
    private suspend fun putImage(job: Slot, index: Int, part: JSONObject, grant: JSONObject) {
        val config = grant.getJSONObject("upload")
        val url = config.getString("url")
        val size = part.getJSONObject("input").getInt("bytes")
        require(
            url.startsWith("https://") &&
                config.getString("method") == "PUT" &&
                size <= config.getInt("max_bytes")
        )
        val headers = config.getJSONObject("headers")
        val bytes = job.loadPhoto(index, size)
        val request =
            Request.Builder()
                .url(url)
                .apply { headers.keys().forEach { header(it, headers.getString(it)) } }
                .put(bytes.toRequestBody("image/jpeg".toMediaType()))
                .build()
        currentCoroutineContext().ensureActive()
        transfer.newCall(request).execute().use {
            if (!it.isSuccessful) throw IOException("图片上传失败，请重试")
        }
    }

    private suspend fun upload(
        job: Slot,
        row: JSONObject,
        base: String,
        index: Int,
        part: JSONObject,
    ): JSONObject {
        val body = part.getJSONObject("input")
        val known = part.str("media_id")
        val grant =
            if (known.isNotEmpty()) {
                try {
                    val result = Api.post(CHAT + "media/$known/renew/")
                    result.takeUnless { it.str("state") in setOf("cancelled", "expired") }
                } catch (e: ApiError) {
                    if (e.status in setOf(404, 410)) null else throw e
                }
            } else null
        if (known.isNotEmpty() && grant == null) {
            part.remove("media_id")
            body.put("client_media_id", uuid())
            job.save(row)
        }
        val media = grant ?: Api.post(base + "media/", body, body.getString("client_media_id"))
        val id = media.getString("media_id")
        check(validId(id) && media.getInt("generation") > 0)
        part.put("media_id", id)
        job.save(row)
        if (media.str("state") == "allocated") putImage(job, index, part, media)
        else check(media.str("state") == "ready")
        return media
    }

    private suspend fun receipt(base: String, id: String): JSONObject? =
        try {
            Api.get(base + "receipts/$id/")
        } catch (e: ApiError) {
            if (e.status == 404) null else throw e
        }

    private suspend fun deliver(job: Slot, row: JSONObject, owner: String): Result {
        val scope = row.getJSONObject("scope")
        val room = scope.getString("room_id")
        check(
            validId(room) &&
                outboxKey(Api.baseUrl, owner, room) == job.key &&
                row.getString("client") == job.id
        )
        if (System.currentTimeMillis() - row.getLong("created") !in 0L..lifetime) {
            job.discard()
            return Result.failure()
        }
        val base = CHAT + "rooms/$room/"
        var result =
            if (row.optBoolean("submitted") || job.cancelled()) receipt(base, job.id) else null
        val parts = row.rows("parts")
        if (job.cancelled()) {
            if (result != null && result.str("state") in setOf("pending", "published")) {
                Api.delete(base + "messages/" + result.getString("message_id") + "/")
            } else if (result == null)
                for (part in parts) {
                    val media = part.str("media_id")
                    if (media.isNotBlank())
                        try {
                            Api.delete(CHAT + "media/$media/")
                        } catch (e: ApiError) {
                            if (e.status !in setOf(404, 410)) throw e
                        }
                }
            job.discard()
            return Result.success()
        }
        if (result == null) {
            val current = Api.get(base)
            check(canDeliver(scope, current, parts.size)) { "会话权限或队伍行程已变化，请重新编辑" }
            val grants =
                parts.mapIndexed { index, part ->
                    currentCoroutineContext().ensureActive()
                    check(!job.cancelled())
                    setProgress(workDataOf("part" to index))
                    job.save(row.put("phase", "uploading").put("index", index))
                    upload(job, row, base, index, part)
                }
            val payload =
                messagePayload(
                    job.id,
                    row.str("text"),
                    row.optBoolean("destination"),
                    row.str("reply").ifBlank { null },
                    grants,
                )
            currentCoroutineContext().ensureActive()
            check(!job.cancelled() && owner == Api.userId)
            job.save(row.put("phase", "sending").put("submitted", true))
            result = Api.post(base + "messages/", payload, job.id)
        }
        check(result.getString("client_message_id") == job.id)
        when (result.str("state")) {
            "published",
            "withdrawn",
            "expired" -> {
                job.discard()
                return Result.success()
            }
            "pending" -> {
                job.save(row.put("phase", "pending"))
                return Result.retry()
            }
            else -> {
                job.save(
                    row.put("phase", "rejected")
                        .put("error", result.str("reason_code").ifBlank { "消息未发布" })
                )
                return Result.failure()
            }
        }
    }

    override suspend fun doWork(): Result {
        val owner = Api.userId?.takeUnless { Api.guest } ?: return Result.failure()
        val key = inputData.getString("slot") ?: return Result.failure()
        val id = inputData.getString("client") ?: return Result.failure()
        if (!validId(key) || !validId(id)) return Result.failure()
        return withContext(Dispatchers.IO + AccountScope(owner)) {
            conversationLocks[Math.floorMod(key.hashCode(), conversationLocks.size)].withLock {
                val job = Slot(File(applicationContext.noBackupFilesDir, "chat-outbox"), key, id)
                val row =
                    runCatching { job.read() }.getOrNull() ?: return@withContext Result.failure()
                if (outboxKey(Api.baseUrl, owner, row.getJSONObject("scope").str("room_id")) != key)
                    return@withContext Result.failure()
                try {
                    deliver(job, row, owner)
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    ensureActive()
                    if (!job.present()) return@withContext Result.failure()
                    val retry = retryDelivery(e) && runAttemptCount < 6
                    val why =
                        when (e) {
                            is ApiError -> e.message
                            is IllegalStateException -> "消息或队伍状态已变化"
                            else -> "发送失败，请检查连接"
                        }
                    job.save(row.put("phase", if (retry) "waiting" else "failed").put("error", why))
                    if (retry) Result.retry() else Result.failure()
                }
            }
        }
    }
}
