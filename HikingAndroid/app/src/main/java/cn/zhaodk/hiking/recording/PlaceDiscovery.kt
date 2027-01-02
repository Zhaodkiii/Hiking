package cn.zhaodk.hiking.recording

import android.content.Context
import androidx.compose.runtime.*
import cn.zhaodk.hiking.core.AccountScope
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.explore.RouteStore
import cn.zhaodk.hiking.social.*
import kotlin.math.*
import kotlinx.coroutines.*
import org.json.JSONObject

/** A location query stays on this device. Request boundary geometry by public destination ID. */
internal fun verifiedInterior(fix: Fix, rings: List<List<Pair<Double, Double>>>): Double? {
    if (
        !fix.valid ||
            fix.accuracy <= 0.0 ||
            fix.accuracy > 30.0 ||
            !insideVerifiedArea(fix.lat, fix.lon, rings)
    )
        return null
    val north = 111195.08
    val east = north * cos(Math.toRadians(fix.lat))
    var minimum = Double.POSITIVE_INFINITY
    for (ring in rings) for (i in 1 until ring.size) {
        val a = ring[i - 1]
        val b = ring[i]
        val x = (fix.lon - a.second) * east
        val y = (fix.lat - a.first) * north
        val dx = (b.second - a.second) * east
        val dy = (b.first - a.first) * north
        val squared = dx * dx + dy * dy
        val t = if (squared == 0.0) 0.0 else ((x * dx + y * dy) / squared).coerceIn(0.0, 1.0)
        minimum = min(minimum, hypot(x - dx * t, y - dy * t))
    }
    return minimum.takeIf { it.isFinite() && it > ceil(fix.accuracy) + 8 }
}

internal fun JSONObject.roomOption(fix: Fix?): RecordRoom? {
    val id = str("room_id")
    if (id.isBlank() || str("room_state") !in setOf("open", "read_only")) return null
    val center = Fix(optDouble("center_lat"), optDouble("center_lon"), 0)
    return RecordRoom(
        id, str("name"),
        distance = if (center.valid) fix?.meters(center) else null,
        destination = str("id").takeIf(::validId),
    )
}

private fun JSONObject.canDiscover(fix: Fix): Boolean {
    if (str("quality") != "verified" || str("room_state") != "open" || str("room_id").isEmpty())
        return false
    val bounds = optJSONObject("boundary_object")?.optJSONArray("bounds") ?: return false
    return fix.lon in bounds.optDouble(0)..bounds.optDouble(2) &&
        fix.lat in bounds.optDouble(1)..bounds.optDouble(3)
}

@Composable
internal fun DiscoverPlaceChannel(
    live: RecordLive,
    context: Context,
    hike: Hike,
    fix: Fix?,
    authorized: Boolean,
) {
    val current by rememberUpdatedState(fix)
    LaunchedEffect(live, authorized) {
        if (!authorized) return@LaunchedEffect
        withContext(AccountScope(hike.owner)) {
            val store = RouteStore(context.applicationContext)
            var entries = emptyList<JSONObject>()
            val geometries = mutableMapOf<String, List<List<Pair<Double, Double>>>>()
            while (isActive && !live.manual && Api.userId == hike.owner) {
                val location = current
                if (
                    !live.canDiscover ||
                        location == null ||
                        location.accuracy !in .001..30.0 ||
                        System.currentTimeMillis() - location.time !in -2000L..12000L
                ) {
                    delay(3_000)
                    continue
                }
                try {
                    if (entries.isEmpty()) {
                        val rows = mutableListOf<JSONObject>()
                        publicPlaces {
                            rows.addAll(it.filter { place -> place.str("room_id").isNotBlank() })
                        }
                        entries = rows
                    }
                    val candidates = entries.filter { it.canDiscover(location) }
                    var best = Double.POSITIVE_INFINITY
                    var found: RecordRoom? = null
                    for (entry in candidates) {
                        val id = entry.str("id")
                        val rings =
                            geometries[id]
                                ?: store
                                    .geometry(id, entry.getJSONObject("boundary_object"), true)
                                    .also { geometries[id] = it }
                        val distance =
                            withContext(Dispatchers.Default) { verifiedInterior(location, rings) }
                                ?: continue
                        if (distance < best) {
                            best = distance
                            found = entry.roomOption(location)
                        }
                    }
                    val latest = current
                    if (
                        found != null &&
                            latest != null &&
                            live.canDiscover &&
                            latest.accuracy in .001..30.0 &&
                            System.currentTimeMillis() - latest.time in -2000L..12000L &&
                            latest.meters(location) < 30 &&
                            Api.userId == hike.owner
                    ) {
                        live.select(found, automatic = true)
                        return@withContext
                    }
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    /* A missing catalog must never stop local recording. */
                }
                delay(20_000)
            }
        }
    }
}

internal suspend fun placeSharing(
    context: Context,
    room: JSONObject,
    minutes: Int,
    avatar: Boolean,
    status: (String) -> Unit,
) {
    val id = room.getString("destination_id")
    val row =
        Api.get("hiking/spatial-catalog/?destinations=$id").rows().single { it.str("id") == id }
    require(
        row.str("quality") == "verified" &&
            row.str("room_id") == room.str("room_id") &&
            row.getInt("boundary_revision") == room.getInt("boundary_revision")
    )
    val rings = RouteStore(context).geometry(id, row.getJSONObject("boundary_object"), true)
    withTimeoutOrNull(minutes * 60_000L) {
        publishPlaceLocation(context, room, rings, avatar, status)
    }
}
