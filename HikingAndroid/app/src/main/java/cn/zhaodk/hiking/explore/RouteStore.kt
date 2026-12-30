package cn.zhaodk.hiking.explore

import android.content.Context
import android.util.AtomicFile
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.recording.Recorder
import cn.zhaodk.hiking.recording.Store
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.security.MessageDigest
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import okhttp3.OkHttpClient
import okhttp3.Request
import okio.ByteString.Companion.toByteString
import org.json.JSONArray
import org.json.JSONObject

private val transfer =
    OkHttpClient.Builder()
        .followRedirects(false)
        .followSslRedirects(false)
        .callTimeout(30, TimeUnit.SECONDS)
        .build()
private val downloadLock = Mutex()

private fun ByteArray.digest() = toByteString().sha256().hex()

private fun JSONObject.verifies(bytes: ByteArray) =
    optInt("size") == bytes.size && bytes.digest() == text("sha256")

private fun JSONObject.matchesGrant(other: JSONObject) =
    getInt("size") == other.getInt("size") && getString("sha256") == other.getString("sha256")

internal suspend fun signedBytes(grant: JSONObject, limit: Int): ByteArray =
    withContext(Dispatchers.IO) {
        val size = grant.getInt("size")
        require(size in 1..limit)
        val request =
            Request.Builder()
                .url(grant.getString("url"))
                .header("Accept-Encoding", "identity")
                .build()
        require(request.isHttps && request.url.username.isEmpty() && request.url.password.isEmpty())
        transfer.newCall(request).execute().use { response ->
            if (response.code == 403) throw ExpiredLink()
            if (response.code in setOf(408, 429) || response.code >= 500)
                throw IOException("Temporary transfer error")
            require(
                response.header("Content-Encoding")?.equals("identity", ignoreCase = true) != false
            )
            check(response.code == 200)
            val source = requireNotNull(response.body).source()
            require(!source.request(size + 1L))
            source.readByteArray().also { require(grant.verifies(it)) }
        }
    }

private class ExpiredLink : IOException()

private suspend fun <T> renewed(block: suspend () -> T): T =
    try {
        block()
    } catch (_: ExpiredLink) {
        block()
    }

internal class RouteStore(context: Context) {
    private val server = Api.baseUrl.toByteArray().digest()
    private val folder = File(context.noBackupFilesDir, "offline-routes/$server")
    private val app = context.applicationContext
    private val denied = context.getSharedPreferences("route-denials-$server", Context.MODE_PRIVATE)

    fun revoked(id: String) = denied.getBoolean(id, false)

    suspend fun reconcile() {
        val ids = (downloaded() + downloaded(true)).map { it.version }.distinct()
        for (batch in ids.chunked(100)) {
            try {
                val body = JSONObject().put("version_ids", JSONArray(batch))
                val response = Api.post("hiking/resource-changes/", body)
                val invisible = deniedVersions(batch, response)
                val change = denied.edit()
                batch.forEach { id ->
                    if (id in invisible) change.putBoolean(id, true) else change.remove(id)
                }
                change.apply()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                return
            } // Offline or legacy servers cannot prove withdrawal.
        }
    }

    private fun requireIdle(id: String) {
        if (
            Recorder.state.value.hike?.referenceVersionId == id ||
                Store.get(app).draft(Api.userId.orEmpty())?.referenceVersionId == id
        )
            throw ReferenceInUse()
    }

    suspend fun replaceRaster(route: Route, uri: android.net.Uri?) =
        withContext(Dispatchers.IO) {
            downloadLock.withLock {
                requireIdle(route.version)
                check(has(route))
                val target = raster(route.version)
                if (uri == null) check(target.delete())
                else importRaster(app, uri, target) { requireIdle(route.version) }
            }
        }

    private val publicCache = File(context.cacheDir, "public-routes/$server")
    private val bookmarks =
        context.getSharedPreferences(
            "places-$server-${Api.userId ?: "guest"}",
            Context.MODE_PRIVATE,
        )

    fun bookmarked(id: String) = bookmarks.contains(id)

    fun savedPlaces() =
        bookmarks.all.mapNotNull { (key, title) ->
            runCatching { Place(JSONObject().put("name", title).put("id", key)) }.getOrNull()
        }

    fun toggle(place: Place) {
        if (bookmarked(place.id)) bookmarks.edit().remove(place.id).apply()
        else bookmarks.edit().putString(place.id, place.name).apply()
    }

    // Cache anonymous map windows only. No search terms, account data, grants or location samples.
    suspend fun page(
        path: String,
        refresh: Boolean = false,
        onCached: suspend (Discovery) -> Unit,
    ): Discovery =
        withContext(Dispatchers.IO) {
            if (!path.startsWith("hiking/map-window/"))
                return@withContext Discovery.parse(Api.get(path))
            val file = File(publicCache, path.toByteArray().digest())
            val age = System.currentTimeMillis() - file.lastModified()
            val preview =
                if (age in 0..86_400_000L)
                    runCatching { Discovery.parse(JSONObject(file.readText())) }.getOrNull()
                else null
            cn.zhaodk.hiking.CacheStats.record(preview != null)
            if (preview != null) {
                if (!refresh && age < if (preview == Discovery()) 60_000L else 300_000L)
                    return@withContext preview
                withContext(Dispatchers.Main) { onCached(preview) }
            }
            val raw = Api.get(path)
            val page = Discovery.parse(raw)
            runCatching {
                publicCache.mkdirs()
                val atomic = AtomicFile(file)
                val out = atomic.startWrite()
                try {
                    out.write(raw.toString().toByteArray())
                    atomic.finishWrite(out)
                } catch (e: IOException) {
                    atomic.failWrite(out)
                }
                publicCache
                    .listFiles()
                    ?.filter { it.name.length == 64 }
                    ?.sortedByDescending { it.lastModified() }
                    ?.drop(96)
                    ?.forEach { it.delete() }
            }
            page
        }

    private fun directory(route: Route) = File(folder, route.version)

    fun raster(versionId: String): File =
        File(File(folder, java.util.UUID.fromString(versionId).toString()), "basemap.mbtiles")

    private fun partial(route: Route) = File(folder, ".partial-${route.version}")

    fun pending(route: Route) = File(partial(route), "manifest").isFile

    fun has(route: Route) = File(directory(route), "manifest").isFile

    fun bytes(route: Route): Long =
        (if (has(route)) directory(route) else partial(route)).listFiles()?.sumOf { it.length() }
            ?: 0L

    private fun readManifest(dir: File) = JSONObject(File(dir, "manifest").readText())

    suspend fun downloaded(paused: Boolean = false) =
        withContext(Dispatchers.IO) {
            folder
                .listFiles()
                ?.filter { it.isDirectory && it.name.startsWith(".partial-") == paused }
                ?.sortedByDescending { it.lastModified() }
                ?.mapNotNull {
                    runCatching {
                            val doc = readManifest(it)
                            val route = Route(doc.getJSONObject("route"))
                            require(it == if (paused) partial(route) else directory(route))
                            validateManifest(doc, route)
                            route
                        }
                        .getOrNull()
                }
                .orEmpty()
        }

    suspend fun remove(route: Route) =
        withContext(Dispatchers.IO) {
            downloadLock.withLock {
                requireIdle(route.version)
                check(directory(route).deleteRecursively() && partial(route).deleteRecursively())
            }
        }

    suspend fun route(initial: Route): Route {
        check(!revoked(initial.version))
        if (has(initial)) return open(initial)
        val updated = Route(Api.get("hiking/route-versions/${initial.version}/"))
        require(initial.matches(updated))
        return updated
    }

    suspend fun geometry(
        id: String,
        descriptor: JSONObject,
        boundary: Boolean,
    ): List<List<LatLon>> = renewed {
        val key = if (boundary) "destination_id" else "version_id"
        val query = JSONObject().put(key + "s", JSONArray().put(id))
        val grant =
            Api.post("hiking/geometry-links/", query).rows().single {
                it.text(key).equals(id, true)
            }
        require(grant.matchesGrant(descriptor))
        val bytes = signedBytes(grant, 2_000_000)
        withContext(Dispatchers.Default) {
            JSONObject(String(bytes, Charsets.UTF_8)).geometryLines(boundary)
        }
    }

    suspend fun reference(route: Route): List<List<LatLon>> {
        if (has(route)) return open(route).preview
        val objectInfo = route.json.optJSONObject("geometry_object") ?: error("缺少完整轨迹")
        return geometry(route.version, objectInfo, false)
    }

    private suspend fun grants(route: Route, ids: List<String>): Map<String, JSONObject> {
        return Api.post(
                "hiking/route-versions/${route.version}/file-links/",
                JSONObject().put("file_ids", JSONArray(ids)),
            )
            .rows("files")
            .associateBy { it.uuid("file_id") }
    }

    suspend fun photo(route: Route, item: JSONObject, large: Boolean): ByteArray =
        withContext(Dispatchers.IO) {
            check(!revoked(route.version))
            val id = item.uuid(if (large) "file_id" else "thumbnail_file_id")
            val file = File(directory(route), id)
            if (file.isFile) {
                val row =
                    readManifest(directory(route)).rows("files").single { it.uuid("file_id") == id }
                return@withContext file.readBytes().also { require(row.verifies(it)) }
            }
            renewed {
                val link = grants(route, listOf(id)).getValue(id)
                val prefix = if (large) "display" else "thumbnail"
                if (!item.isNull(prefix + "_sha256"))
                    require(
                        item.text(prefix + "_sha256") == link.text("sha256") &&
                            item.getLong(prefix + "_size") == link.getLong("size")
                    )
                signedBytes(link, 64 * 1024 * 1024)
            }
        }

    suspend fun install(route: Route, progress: (Float) -> Unit): Route =
        withContext(Dispatchers.IO) {
            downloadLock.withLock {
                if (has(route)) return@withLock open(route)
                val manifest = renewed {
                    val grant =
                        Api.get(
                            "hiking/routes/${route.id}/versions/${route.number}/offline-manifest/"
                        )
                    require(grant.uuid("version_id") == route.version)
                    JSONObject(String(signedBytes(grant, 24 * 1024 * 1024), Charsets.UTF_8))
                }
                val required = validateManifest(manifest, route)
                val staging = partial(route)
                check(staging.mkdirs() || staging.isDirectory)
                // A fresh signed manifest authorizes each continuation. A changed descriptor
                // invalidates
                // just its own prefix. Never persist signed transfer URLs.
                val old =
                    runCatching {
                            readManifest(staging).rows("files").associateBy { it.uuid("file_id") }
                        }
                        .getOrDefault(emptyMap())
                val entries = required.associateBy { it.uuid("file_id") }
                staging.listFiles()?.forEach { file ->
                    val asset = entries[file.name]
                    val known = old[file.name]
                    if (
                        file.name != "manifest" &&
                            (asset == null ||
                                known == null ||
                                !asset.matchesGrant(known) ||
                                file.length() > asset.getLong("size"))
                    )
                        check(file.delete())
                }
                val index = AtomicFile(File(staging, "manifest"))
                val out = index.startWrite()
                try {
                    out.write(manifest.toString().toByteArray())
                    index.finishWrite(out)
                } catch (e: IOException) {
                    index.failWrite(out)
                    throw e
                }
                val size = required.sumOf { it.getLong("size") }
                val missing =
                    required.filterNot { asset ->
                        ensureActive()
                        val file = File(staging, asset.uuid("file_id"))
                        if (file.length() != asset.getLong("size")) false
                        else if (file.validAsset(asset)) true
                        else {
                            check(file.delete())
                            false
                        }
                    }
                var copied = entries.keys.sumOf { File(staging, it).length() }
                require(staging.usableSpace > size - copied + 1_000_000_000L)
                suspend fun report() =
                    withContext(Dispatchers.Main) { progress(copied.toFloat() / size) }
                report()
                for (batch in missing.chunked(20)) {
                    val links = grants(route, batch.map { it.uuid("file_id") })
                    for (entry in batch) {
                        ensureActive()
                        val id = entry.uuid("file_id")
                        val file = File(staging, id)
                        val base = copied - file.length()
                        var link = links.getValue(id)
                        renewed {
                            require(entry.matchesGrant(link))
                            try {
                                streamAsset(link, file) { length ->
                                    copied = base + length
                                    report()
                                }
                            } catch (expired: ExpiredLink) {
                                link = grants(route, listOf(id)).getValue(id)
                                throw expired
                            }
                        }
                    }
                }
                val full = open(route, staging)
                ensureActive()
                check(staging.renameTo(directory(route)))
                full
            }
        }

    private suspend fun open(route: Route, dir: File = directory(route)): Route =
        withContext(Dispatchers.IO) {
            val manifest = readManifest(dir)
            val required = validateManifest(manifest, route)
            for (asset in required.filter { it.text("role") == "thumbnail" }) {
                ensureActive()
                require(File(dir, asset.uuid("file_id")).validAsset(asset))
            }
            fun read(role: String): JSONObject {
                val asset = required.single { it.text("role") == role }
                val bytes = File(dir, asset.uuid("file_id")).readBytes()
                require(asset.verifies(bytes))
                return JSONObject(String(bytes, Charsets.UTF_8))
            }
            val geometry = read("track")
            geometry.geometryLines()
            val data = read("waypoints")
            require(data.uuid("route_id") == route.id && data.getInt("version_no") == route.number)
            val points = data.rows("waypoints")
            require(
                points.all { it.coords() != null } &&
                    points.distinctBy { it.uuid("id") }.size == points.size
            )
            val photos = data.rows("photos") + points.flatMap { it.rows("photos") }
            val files = manifest.rows("files")
            require(photos.size <= 1000 && files.size == 2 + 2 * photos.size)
            fun ids(role: String) =
                files.filter { it.text("role") == role }.map { it.uuid("file_id") }.toSet()
            require(photos.map { it.uuid("thumbnail_file_id") }.toSet() == ids("thumbnail"))
            require(photos.map { it.uuid("file_id") }.toSet() == ids("photo"))
            require(photos.size == ids("photo").size && photos.size == ids("thumbnail").size)
            val metadata = manifest.getJSONObject("route")
            metadata
                .put("waypoints", data.getJSONArray("waypoints"))
                .put("photos", data.optJSONArray("photos") ?: JSONArray())
            metadata.put("geometry", geometry).remove("geometry_object")
            Route(metadata)
        }
}

internal fun validateManifest(doc: JSONObject, route: Route): List<JSONObject> {
    require(doc.getInt("schema_version") == 1 && doc.uuid("route_id") == route.id)
    require(doc.uuid("version_id") == route.version && doc.getInt("version_no") == route.number)
    require(route.matches(Route(doc.getJSONObject("route"))))
    val box = doc.getJSONArray("bbox")
    require(box.length() == 4 && box.getDouble(1) <= box.getDouble(3))
    for (i in listOf(0, 2)) require((box.getDouble(i + 1) to box.getDouble(i)).valid())
    val files = doc.rows("files")
    require(files.size in 2..2002 && files.distinctBy { it.uuid("file_id") }.size == files.size)
    require(files.distinctBy { it.getString("path") }.size == files.size)
    val digest = Regex("[0-9a-f]{64}")
    for (file in files) {
        val role = file.text("role")
        require(role in listOf("track", "waypoints", "thumbnail", "photo"))
        require(file.getBoolean("required") == (role != "photo"))
        val path = file.getString("path")
        require(
            path.none { it == '\\' || it.isISOControl() } &&
                path.split('/').none { it in setOf("", ".", "..") }
        )
        require(
            file.getLong("size") in 1L..(64L * 1024 * 1024) &&
                digest.matches(file.getString("sha256"))
        )
    }
    require(files.single { it.text("role") == "track" }.getLong("size") <= 2_000_000)
    require(files.single { it.text("role") == "waypoints" }.getLong("size") <= 24 * 1024 * 1024)
    require(
        files.sumOf { it.getLong("size") } == doc.getLong("total_bytes") &&
            doc.getLong("total_bytes") <= 8L shl 30
    )
    return files.filter { it.getBoolean("required") }
}

internal fun File.validAsset(descriptor: JSONObject): Boolean {
    if (!isFile || length() != descriptor.getLong("size")) return false
    val digest = MessageDigest.getInstance("SHA-256")
    inputStream().buffered().use { input ->
        val bytes = ByteArray(64 * 1024)
        while (true) {
            val n = input.read(bytes)
            if (n == -1) break
            digest.update(bytes, 0, n)
        }
    }
    return digest.digest().toByteString().hex() == descriptor.getString("sha256")
}

internal fun resumeOffset(code: Int, contentRange: String?, prefix: Long, size: Long): Long {
    require(prefix in 0 until size)
    if (code == 200) return 0L
    require(code == 206 && contentRange == "bytes $prefix-${size - 1}/$size")
    return prefix
}

private suspend fun streamAsset(link: JSONObject, file: File, report: suspend (Long) -> Unit) {
    val size = link.getLong("size")
    val prefix = file.length()
    val request =
        Request.Builder()
            .url(link.getString("url"))
            .header("Accept-Encoding", "identity")
            .apply { if (prefix > 0) header("Range", "bytes=$prefix-") }
            .build()
    require(request.isHttps && request.url.username.isEmpty() && request.url.password.isEmpty())
    transfer.newCall(request).execute().use { response ->
        if (response.code == 403) throw ExpiredLink()
        if (response.code in setOf(408, 429) || response.code >= 500)
            throw IOException("Temporary transfer error")
        require(response.header("Content-Encoding")?.equals("identity", ignoreCase = true) != false)
        val offset = resumeOffset(response.code, response.header("Content-Range"), prefix, size)
        val body = requireNotNull(response.body)
        require(body.contentLength() == -1L || body.contentLength() == size - offset)
        val input = body.byteStream()
        var length = offset
        var last = length
        val buffer = ByteArray(64 * 1024)
        FileOutputStream(file, offset > 0L).buffered().use { output ->
            while (true) {
                currentCoroutineContext().ensureActive()
                val n = input.read(buffer)
                if (n == -1) break
                length += n
                require(length <= size)
                output.write(buffer, 0, n)
                if (length - last >= 262144) {
                    report(length)
                    last = length
                }
            }
        }
        require(length == size)
        if (!file.validAsset(link)) {
            file.delete()
            throw IOException("文件校验失败")
        }
        report(length)
    }
}

internal class ReferenceInUse : IllegalStateException()

internal fun deniedVersions(batch: List<String>, response: JSONObject): Set<String> {
    val values = response.getJSONArray("visible_version_ids")
    val visible =
        List(values.length()) { java.util.UUID.fromString(values.getString(it)).toString() }
    require(visible.all { it in batch } && visible.distinct().size == visible.size)
    return batch.toSet() - visible.toSet()
}
