package cn.zhaodk.hiking.social

import androidx.compose.runtime.*
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import cn.zhaodk.hiking.core.AccountScope
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.ApiError
import cn.zhaodk.hiking.core.tr
import java.time.Instant
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject

/** A foreground-only room feed. The map and recorder never advance read receipts. */
@Stable
internal class QuickChat(
    private val roomId: String?,
    private val owner: String?,
    private val scope: CoroutineScope,
) {
    var room by mutableStateOf<JSONObject?>(null)
        private set

    var messages by mutableStateOf<List<JSONObject>>(emptyList())
        private set

    var error by mutableStateOf<String?>(null)
        private set

    var online by mutableStateOf(false)
        private set

    var sending by mutableStateOf(false)
        private set

    private var watermark = "0"
    private val mutex = Mutex()
    private var retry: JSONObject? = null
    private val base = CHAT + "rooms/$roomId/"

    private fun clear() {
        room = null
        messages = emptyList()
        online = false
    }

    private suspend fun update(bootstrap: Boolean = false) =
        mutex.withLock {
            val current = if (bootstrap || room == null) Api.get(base) else requireNotNull(room)
            val page = Api.get(base + "messages/?limit=30")
            if (current.optInt("visibility_revision") != page.optInt("visibility_revision")) {
                clear()
                error(tr("会话权限已更新", "Chat access changed"))
            }
            watermark = page.str("watermark").ifBlank { "0" }
            room = current
            messages =
                page.rows().filter { it.str("room_id") == roomId && it.str("body").isNotEmpty() }
            online = true
            error = null
        }

    internal suspend fun listen() {
        if (owner == null || roomId.isNullOrBlank() || !validId(roomId)) return
        withContext(AccountScope(owner)) {
            var delayMs = 1500L
            try {
                while (isActive && Api.userId == owner) {
                    try {
                        update(true)
                        delayMs = 1500L
                        val revision = room?.getInt("visibility_revision") ?: break
                        val expiry = instant(room!!.str("read_valid_until"))
                        val span =
                            expiry?.let { it.toEpochMilli() - System.currentTimeMillis() } ?: 90000L
                        withTimeoutOrNull(span.coerceIn(1500L, 90000L)) {
                            observe(roomId, revision, { watermark }) { event ->
                                when (event.str("type")) {
                                    "access.revoked" -> {
                                        clear()
                                        throw CancellationException()
                                    }
                                    "ready" -> Unit
                                    "subscribed" ->
                                        if (!online || event.str("watermark") != watermark) update()
                                    else -> {
                                        delay(130)
                                        try {
                                            update(true)
                                        } catch (e: ApiError) {
                                            if (e.status in setOf(401, 403, 404)) clear()
                                            throw e
                                        }
                                    }
                                }
                            }
                        }
                        if (expiry?.isBefore(Instant.now()) == true) clear()
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        online = false
                        error = e.message
                        if (e is ApiError && e.status in setOf(401, 403, 404)) {
                            clear()
                            return@withContext
                        }
                        delay(delayMs)
                        delayMs = (delayMs * 2).coerceAtMost(30000L)
                    }
                }
            } finally {
                clear()
            }
        }
    }

    fun send(text: String, sent: () -> Unit = {}) {
        val snapshot = room ?: return
        if (owner == null || owner != Api.userId || text.isBlank() || sending) return
        if ("text" !in snapshot.options("capabilities")) {
            error = tr("当前会话只读", "Read-only chat")
            return
        }
        val payload =
            retry?.takeIf { it.str("body") == text.trim() }
                ?: messagePayload(
                    uuid(),
                    text,
                    snapshot.str("type") == "destination",
                    null,
                    emptyList(),
                )
        sending = true
        retry = payload
        scope.launch(AccountScope(owner)) {
            try {
                val result =
                    Api.post(base + "messages/", payload, payload.getString("client_message_id"))
                check(result.str("state") in setOf("pending", "published")) {
                    tr("消息未发布", "Message unavailable")
                }
                retry = null
                sent()
                update()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = e.message
            } finally {
                sending = false
            }
        }
    }
}

@Composable
internal fun rememberQuickChat(roomId: String?): QuickChat {
    val owner = Api.userId?.takeUnless { Api.guest }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val scope = rememberCoroutineScope()
    val chat = remember(roomId, owner) { QuickChat(roomId, owner, scope) }
    LaunchedEffect(chat, lifecycle) {
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) { chat.listen() }
    }
    return chat
}
