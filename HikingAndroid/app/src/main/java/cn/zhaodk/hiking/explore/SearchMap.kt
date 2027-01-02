package cn.zhaodk.hiking.explore

import android.net.Uri
import androidx.compose.runtime.*
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.tr
import kotlin.math.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive

/** Destinations have their own pagination. A route's parent is not necessarily a name match. */
@Stable
internal class PlaceResults {
    var items by mutableStateOf(emptyList<Place>())
    var busy by mutableStateOf(true)
    var failed by mutableStateOf(false)
    var cursor by mutableStateOf("")
    var request by mutableIntStateOf(0)

    fun more() {
        if (!busy) request++
    }
}

@Composable
internal fun rememberPlaceResults(query: String): PlaceResults {
    val page = remember(query) { PlaceResults() }
    LaunchedEffect(page, page.request) {
        if (query.isEmpty()) {
            page.busy = false
            return@LaunchedEffect
        }
        page.busy = true
        page.failed = false
        try {
            if (page.request == 0) delay(280)
            val tail = if (page.cursor.isEmpty()) "" else "&cursor=${Uri.encode(page.cursor)}"
            val response = Api.get("hiking/destinations/?$query$tail")
            ensureActive()
            page.items = (page.items + response.rows().map(::Place)).distinctBy { it.id }
            page.cursor = response.text("next_cursor").takeUnless { it == page.cursor }.orEmpty()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            page.failed = true
        } finally {
            page.busy = false
        }
    }
    return page
}

internal fun searchGroups(
    places: List<Place>,
    routes: List<Route>,
    scope: Layer,
    area: MapViewport?,
): List<Group> = buildList {
    if (scope != Layer.Routes) places.forEach { place ->
        if (area == null || place.center?.let(area::containsPoint) == true) add(Group(place, emptyList()))
    }
    if (scope != Layer.Places) routes.forEach { route ->
        if (area == null || area.intersects(route.preview)) add(Group(null, listOf(route)))
    }
}

/** Clip each projected segment against the exposed map, including crossings with both ends offscreen.
 * Do not bridge multipart tracks or turn a dateline crossing into a line across the whole world. */
internal fun MapViewport.intersects(lines: List<List<LatLon>>): Boolean {
    fun y(lat: Double) = asinh(tan(Math.toRadians(lat.coerceIn(-85.051129, 85.051129))))
    val ymin = y(south)
    val ymax = y(north)
    val right = if (east < west) east + 360.0 else east
    val midpoint = (west + right) * .5
    fun hit(x: Double, y: Double, dx: Double, dy: Double): Boolean {
        var lo = 0.0
        var hi = 1.0
        fun clip(start: Double, delta: Double, minEdge: Double, maxEdge: Double): Boolean {
            if (delta == 0.0) return start in minEdge..maxEdge
            val a = (minEdge - start) / delta
            val b = (maxEdge - start) / delta
            lo = max(lo, min(a, b))
            hi = min(hi, max(a, b))
            return hi >= lo
        }
        return clip(x, dx, west, right) && clip(y, dy, ymin, ymax)
    }
    for (line in lines) {
        if (line.size < 2) continue
        var a = line.first()
        var ay = y(a.first)
        for (i in 1..line.lastIndex) {
            val b = line[i]
            val by = y(b.first)
            val dx = Math.IEEEremainder(b.second - a.second, 360.0)
            val x = a.second + 360.0 * round((midpoint - a.second - dx / 2) / 360.0)
            if (hit(x, ay, dx, by - ay)) return true
            a = b
            ay = by
        }
    }
    return false
}

internal fun routeEndpoints(lines: List<List<LatLon>>): List<MapPin> = buildList {
    val start = lines.firstOrNull()?.firstOrNull() ?: return@buildList
    val end = lines.lastOrNull()?.lastOrNull() ?: return@buildList
    add(MapPin("start", start, tr("起点", "Start"), endpoint = true))
    if (metersBetween(start, end) > 25.0) add(MapPin("end", end, tr("终点", "Finish"), endpoint = true))
}
