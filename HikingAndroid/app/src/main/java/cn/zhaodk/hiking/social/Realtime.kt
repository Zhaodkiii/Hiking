package cn.zhaodk.hiking.social

import cn.zhaodk.hiking.core.Api
import kotlinx.coroutines.*
import kotlinx.coroutines.channels.Channel
import okhttp3.*
import org.json.JSONObject

private const val route = "/ws/v1/hiking/map-chat/"

internal fun socketAddress(base: String, path: String): String {
    val mount = base.trimEnd('/').removeSuffix("/api/v1").trimEnd('/')
    val uri = java.net.URI(mount)
    require(uri.host != null && uri.userInfo == null && uri.scheme in setOf("https", "http"))
    require(path == route || path == uri.rawPath + route)
    return mount.replaceFirst("http", "ws") + route
}

internal val transfer =
    OkHttpClient.Builder().followRedirects(false).followSslRedirects(false).build()

// A reconnect always consumes a fresh one-use ticket. HTTP remains the source of truth.
internal suspend fun observe(
    room: String? = null,
    revision: Int = 0,
    watermark: () -> String = { "0" },
    positionsOnly: Boolean = false,
    receive: suspend (JSONObject) -> Unit,
) {
    var backoff = 1000L
    val owner = Api.userId ?: return
    while (currentCoroutineContext().isActive && Api.userId == owner) {
        val events = Channel<JSONObject>(128)
        var socket: WebSocket? = null
        try {
            val ticket =
                Api.post(
                    CHAT + "realtime-tickets/",
                    obj("room_id" to room?.takeIf { positionsOnly }),
                )
            val target = socketAddress(Api.baseUrl, ticket.getString("socket_path"))
            val ws =
                transfer.newWebSocket(
                    Request.Builder().url(target).build(),
                    object : WebSocketListener() {
                        override fun onOpen(webSocket: WebSocket, response: Response) {
                            webSocket.send(
                                obj(
                                        "type" to "auth",
                                        "id" to uuid(),
                                        "ticket" to ticket.getString("ticket"),
                                        "positions_only" to true.takeIf { positionsOnly },
                                    )
                                    .toString()
                            )
                        }

                        override fun onMessage(webSocket: WebSocket, text: String) {
                            if (
                                text.length > 65536 ||
                                    !runCatching { events.trySend(JSONObject(text)).isSuccess }
                                        .getOrDefault(false)
                            ) {
                                events.close()
                            }
                        }

                        override fun onFailure(
                            webSocket: WebSocket,
                            t: Throwable,
                            response: Response?,
                        ) {
                            events.close()
                        }

                        override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                            events.close()
                        }
                    },
                )
            socket = ws
            coroutineScope {
                var ping: Job? = null
                try {
                    while (isActive && Api.userId == owner) {
                        val frame =
                            withTimeoutOrNull(55000) { events.receiveCatching().getOrNull() }
                                ?: break
                        when (frame.str("type")) {
                            "ready" -> {
                                backoff = 1000L
                                if (room != null && !positionsOnly)
                                    ws.send(
                                        obj(
                                                "type" to "subscribe",
                                                "id" to uuid(),
                                                "room_id" to room,
                                                "after" to watermark(),
                                                "visibility_revision" to revision,
                                            )
                                            .toString()
                                    )
                                ping = launch {
                                    while (isActive) {
                                        delay(
                                            frame.optInt("heartbeat_seconds", 25).coerceIn(5, 30) *
                                                1000L
                                        )
                                        ws.send(
                                            obj(
                                                    "type" to "ping",
                                                    "id" to uuid(),
                                                    "room_id" to room,
                                                    "after" to
                                                        room
                                                            ?.takeUnless { positionsOnly }
                                                            ?.let { watermark() },
                                                )
                                                .toString()
                                        )
                                    }
                                }
                            }
                            "error" -> break
                            "pong" ->
                                if (
                                    positionsOnly ||
                                        room == null ||
                                        frame.str("watermark") == watermark()
                                )
                                    continue
                        }
                        receive(frame)
                        if (frame.str("type") == "access.revoked") return@coroutineScope
                    }
                } finally {
                    ping?.cancel()
                }
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            if ("IM_DISABLED" in e.message.orEmpty()) return
        } finally {
            events.close()
            socket?.cancel()
        }
        delay(backoff)
        backoff = (backoff * 2).coerceAtMost(30_000)
    }
}

// Merge only complete frames. A delayed HTTP result cannot restore a marker removed by a newer
// socket frame.
internal class PositionAccumulator(private val roomId: String, private val team: Boolean) {
    private val data = linkedMapOf<String, JSONObject>()
    private var synced = false
    private var newest = java.time.Instant.MIN
    private var pending = false
    var revoked = false
        private set

    fun frame(event: JSONObject): List<JSONObject>? {
        if (revoked || event.str("room_id") != roomId) return null
        when (event.str("type")) {
            "access.revoked" -> {
                revoked = true
                data.clear()
                return emptyList()
            }
            "resync_required" -> {
                synced = false
                pending = false
                data.clear()
                return emptyList()
            }
            (if (team) "team.positions" else "avatar.positions") -> Unit
            else -> return null
        }
        val page = event.optJSONObject(if (team) "positions" else "avatars") ?: return null
        if (event.optBoolean("reset")) {
            data.clear()
            synced = true
        }
        if (!synced) return null
        event.options("removed").forEach { data.remove(it) }
        page.rows().forEach {
            if (it.str("session_id").isNotEmpty()) data[it.str("session_id")] = it
        }
        pending = event.optBoolean("more")
        if (pending || !fresh(page)) return null
        return data.values.toList()
    }

    fun snapshot(page: JSONObject): List<JSONObject>? =
        if (!revoked && !pending && fresh(page)) page.rows() else null

    private fun fresh(page: JSONObject): Boolean {
        val at = instant(page.str("server_time")) ?: return false
        if (at <= newest) return false
        newest = at
        return true
    }
}
