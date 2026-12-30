package cn.zhaodk.hiking.social

import android.content.Context
import android.util.AtomicFile
import cn.zhaodk.hiking.core.Api
import java.io.File
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

/**
 * Cache a bounded read-only projection. Never persist location, pins, media links or capabilities.
 */
internal fun recentText(data: List<JSONObject>, inbox: Boolean): JSONArray {
    val fields =
        if (inbox) listOf("room_id", "type", "title", "unread", "pinned", "muted", "latest_at")
        else listOf("id", "mine", "body", "published_at")
    return JSONArray().apply {
        for (row in data) {
            if (inbox && row.str("room_id").isBlank()) continue
            if (
                !inbox &&
                    (row.str("id").isBlank() || row.str("body").isBlank() || !row.isNull("pin"))
            )
                continue
            val item = JSONObject()
            fields.forEach { field -> if (!row.isNull(field)) item.put(field, row.get(field)) }
            if (!inbox)
                row.optJSONObject("author")?.let {
                    item.put("author", obj("name" to it.str("name")))
                }
            put(item)
        }
    }
}

internal class RecentChats(
    context: Context,
    private val owner: String?,
    private val room: String? = null,
) {
    private val directory = File(context.cacheDir, "recent-chats")
    private val key =
        UUID.nameUUIDFromBytes((Api.baseUrl + "/" + owner + "/" + room).toByteArray()).toString()
    private val file = AtomicFile(File(directory, key))

    suspend fun write(data: List<JSONObject>) =
        withContext(Dispatchers.IO) {
            if (owner == null || Api.userId != owner) return@withContext
            runCatching {
                val value =
                    obj(
                        "items" to recentText(data, room == null),
                        "at" to System.currentTimeMillis(),
                    )
                val bytes = Api.encodeCache(value, key)
                if (bytes.size > 512 * 1024) {
                    file.delete()
                    return@runCatching
                }
                directory.mkdirs()
                val out = file.startWrite()
                try {
                    out.write(bytes)
                    file.finishWrite(out)
                } catch (e: Exception) {
                    file.failWrite(out)
                    throw e
                }
                directory
                    .listFiles()
                    ?.filter { it.name.length == 36 }
                    ?.sortedByDescending { it.lastModified() }
                    ?.drop(48)
                    ?.forEach { it.delete() }
            }
            Unit
        }

    suspend fun read(): List<JSONObject>? =
        withContext(Dispatchers.IO) {
            if (owner == null || owner != Api.userId) return@withContext null
            runCatching {
                    val cached = Api.decodeCache(file.readFully(), key)
                    if (System.currentTimeMillis() - cached.getLong("at") !in 0L..86_400_000L) {
                        file.delete()
                        null
                    } else cached.rows()
                }
                .getOrNull()
        }

    fun clear() {
        file.delete()
    }
}
