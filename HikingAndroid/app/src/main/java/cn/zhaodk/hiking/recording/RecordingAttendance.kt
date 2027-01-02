package cn.zhaodk.hiking.recording

import cn.zhaodk.hiking.core.AccountScope
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.ApiError
import cn.zhaodk.hiking.social.CHAT
import cn.zhaodk.hiking.social.obj
import cn.zhaodk.hiking.social.uuid
import cn.zhaodk.hiking.social.validId
import java.io.IOException
import kotlinx.coroutines.*

/**
 * Keyed by the local recording and the plan, never by the visible page.
 * The local track, route and GPS samples are not sent in attendance reports.
 */
internal class RecordingAttendance(
    private val scope: CoroutineScope,
    private val report: suspend (String, String, String, String) -> Unit,
) {
    private data class Membership(val id: String, val start: Job)
    private val started = mutableMapOf<Pair<String, String>, Membership>()

    @Synchronized
    fun enter(hike: Hike, plan: String) {
        if (hike.owner.isEmpty() || hike.pauseReason != null || hike.complete || !validId(plan)) return
        started.getOrPut(hike.id to plan) {
            val id = uuid()
            Membership(id, scope.launch { report(hike.owner, plan, id, "resume_activity") })
        }
    }

    @Synchronized
    fun finish(hike: Hike) {
        if (!hike.complete) return
        for (key in started.keys.filter { it.first == hike.id }) {
            val activity = started.remove(key) ?: continue
            scope.launch {
                activity.start.join()
                report(hike.owner, key.second, activity.id, "finish_activity")
            }
        }
    }
}

internal val teamAttendance =
    RecordingAttendance(CoroutineScope(SupervisorJob() + Dispatchers.IO)) { owner, plan, id, action ->
        val key = uuid()
        for (wait in listOf(0L, 2_000L, 8_000L)) {
            delay(wait)
            if (Api.userId != owner || Api.guest) break
            try {
                withContext(AccountScope(owner)) {
                    Api.post(
                        CHAT + "plan-live/$plan/",
                        obj("action" to action, "activity_id" to id),
                        key,
                    )
                }
                break
            } catch (e: CancellationException) {
                throw e
            } catch (_: ApiError) {
                break
            } catch (_: IOException) {
                // Retry transport failures with the same idempotency key.
            } catch (_: Exception) {
                break
            }
        }
    }
