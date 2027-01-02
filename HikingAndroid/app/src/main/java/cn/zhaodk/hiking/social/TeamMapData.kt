package cn.zhaodk.hiking.social

import androidx.compose.runtime.*
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import cn.zhaodk.hiking.core.AccountScope
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.ApiError
import cn.zhaodk.hiking.explore.LatLon
import cn.zhaodk.hiking.explore.MapPin
import cn.zhaodk.hiking.explore.Route
import cn.zhaodk.hiking.explore.RouteStore
import cn.zhaodk.hiking.explore.SegmentedTrack
import cn.zhaodk.hiking.explore.coords
import cn.zhaodk.hiking.explore.valid
import cn.zhaodk.hiking.recording.Fix
import cn.zhaodk.hiking.recording.Hike
import java.time.Duration
import java.time.Instant
import kotlin.math.*
import kotlinx.coroutines.*
import org.json.JSONObject

internal fun recordingOnTeam(hike: Hike?, owner: String, plan: String) =
    hike != null && hike.owner == owner && hike.end == null && hike.pauseReason == null &&
        plan.isNotBlank() && hike.planId == plan

internal fun checkedTeamRoute(route: Route, version: String, destination: String?) {
    check(route.version.equals(version, true)) { "线路版本已变更，请重新选择。" }
    check(destination.isNullOrBlank() || route.placeId.equals(destination, true)) { "请选择队伍目的地的线路。" }
    check(!route.json.optBoolean("demo") && route.json.str("coverage") in setOf("complete", "partial")) {
        "请选择有轨迹覆盖信息的公开线路。"
    }
    check(route.distance.isFinite() && route.distance > 0) { "未能确认完整轨迹，请重试或选择其他线路。" }
}

internal suspend fun RouteStore.verifiedTeamRoute(version: String, destination: String?): SegmentedTrack {
    check(validId(version) && !revoked(version)) { "线路版本已变更，请重新选择。" }
    val route = Route(Api.get("hiking/route-versions/$version/"))
    checkedTeamRoute(route, version, destination)
    val lines = if (route.json.isNull("geometry_object") && !has(route)) route.preview else reference(route)
    check(lines.isNotEmpty() && lines.all { it.size >= 2 && it.all { p -> p.valid() } }) {
        "未能确认完整轨迹，请重试或选择其他线路。"
    }
    return route.track(lines)
}

// Position sharing reports progress over the entire route. A gap between segments
// contributes no distance and is never a candidate for matching a GPS sample.
internal fun teamProgress(fix: Fix, lines: List<List<LatLon>>): Double? {
    var total = 0.0
    var offset = 0.0
    var closest = Double.POSITIVE_INFINITY
    val north = 111195.08
    val east = north * cos(Math.toRadians(fix.lat))
    fun wrapped(degrees: Double) = degrees - 360 * round(degrees / 360)
    for (line in lines) {
        for (i in 1 until line.size) {
            val start = line[i-1]
            val end = line[i]
            val x = wrapped(fix.lon - start.second) * east
            val y = (fix.lat - start.first) * north
            val dx = wrapped(end.second - start.second) * east
            val dy = (end.first - start.first) * north
            val norm = dx*dx + dy*dy
            if (norm == 0.0) continue
            val t = ((x*dx + y*dy) / norm).coerceIn(0.0, 1.0)
            val gap = hypot(x - dx*t, y - dy*t)
            val meters = Fix(start.first, start.second, 0).meters(Fix(end.first, end.second, 0))
            if (gap < closest) {
                closest = gap
                offset = total + t * meters
            }
            total += meters
        }
    }
    if (total <= 0 || closest > max(50.0, fix.accuracy)) return null
    return (offset / total).coerceIn(0.0, 1.0)
}

internal data class TeamPosition(val pin: MapPin, val author: JSONObject, val area: String, val sampled: Instant)

internal fun teamPosition(row: JSONObject, now: Instant, fix: Fix?): TeamPosition? {
    val expires = instant(row.str("expires_at")) ?: return null
    val sampled = instant(row.str("sampled_at")) ?: return null
    val point = row.optJSONObject("point")?.coords() ?: return null
    val author = row.optJSONObject("author") ?: return null
    val key = row.str("session_id")
    if (key.isBlank() || author.str("id").isBlank() || expires <= now) return null
    val area = buildList {
        add(if (row.optBoolean("stationary")) "已停留" else "队员")
        row.optDouble("progress").takeIf { it in 0.0..1.0 }?.let { add("线路 ${(it * 100).toInt()}%") }
        row.optDouble("heading_deg").takeIf { it >= 0 && it < 360 }?.let { add("朝向 ${it.toInt()}°") }
        if (fix != null && abs(now.toEpochMilli() - fix.time) < 30000) {
            val meters = fix.meters(Fix(point.first, point.second, 0)).toInt()
            add("距你 $meters 米")
        }
    }.joinToString(" · ")
    val pin = MapPin(key, point, author.str("name"), avatar = author.str("avatar_url"),
        avatarLook = (row.optJSONObject("look") ?: author.optJSONObject("avatar_look"))?.toString())
    return TeamPosition(pin, author, area, sampled)
}

@Stable
internal class TeamPositions {
    var rows by mutableStateOf(emptyList<JSONObject>())
    var offset by mutableLongStateOf(0L)
    var delayed by mutableStateOf(false)
    var revoked by mutableStateOf(false)
}

@Composable
internal fun monitorTeam(owner: String, roomId: String, plan: String, revision: Int, enabled: Boolean, retry: Int): TeamPositions {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val result = remember(owner, roomId, plan, revision, retry, enabled) { TeamPositions() }
    LaunchedEffect(result, lifecycle) {
        if (!enabled || revision < 0) return@LaunchedEffect
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            try {
                withContext(AccountScope(owner)) {
                    val session = this
                    val buffer = PositionAccumulator(roomId, true)
                    fun revoke() {
                        result.revoked = true
                        result.rows = emptyList()
                        session.cancel()
                    }
                    fun accept(page: JSONObject, items: List<JSONObject>?) {
                        if (items == null) return
                        if (page.optInt("member_revision", -1) != revision) {
                            revoke()
                            return
                        }
                        result.offset = instant(page.str("server_time"))?.let {
                            Duration.between(Instant.now(), it).toMillis()
                        } ?: 0
                        result.rows = items
                        result.delayed = false
                    }
                    launch {
                        observe(roomId, positionsOnly = true) { event ->
                            val items = buffer.frame(event)
                            when {
                                buffer.revoked -> revoke()
                                event.str("type") == "resync_required" -> result.rows = emptyList()
                                else -> event.optJSONObject("positions")?.let { accept(it, items) }
                            }
                        }
                    }
                    while (isActive) {
                        try {
                            val page = Api.get(CHAT + "teams/$plan/positions/")
                            ensureActive()
                            accept(page, buffer.snapshot(page))
                        } catch (e: CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            if (e is ApiError && e.status in setOf(401,403,404)) revoke()
                            else result.delayed = true
                        }
                        delay(60000)
                    }
                }
            } finally {
                result.rows = emptyList()
            }
        }
    }
    return result
}
