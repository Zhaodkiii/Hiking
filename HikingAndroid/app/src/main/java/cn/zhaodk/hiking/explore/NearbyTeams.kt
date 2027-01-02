package cn.zhaodk.hiking.explore

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import cn.zhaodk.hiking.core.AccountScope
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.tr
import cn.zhaodk.hiking.social.NearbyTeamCard
import cn.zhaodk.hiking.social.instant
import cn.zhaodk.hiking.social.nearbyTeams
import cn.zhaodk.hiking.social.visibleNearbyTeam
import java.time.Duration
import java.time.Instant
import java.util.Locale
import kotlinx.coroutines.*
import org.json.JSONObject

internal fun MapViewport.discoveryCenter() =
    center.takeIf { it.valid() && north > south && north - south < 1.0 }

// The panel receives only a public, rounded map cell. Browsing does not acquire a GPS lease.
internal fun teamPanelTarget(view: MapViewport?): String =
    view?.discoveryCenter()?.let { (lat, lon) ->
        String.format(Locale.ROOT, "teampanel:%.2f,%.2f", lat, lon)
    } ?: "teampanel"

internal fun nearbyCells(rows: List<JSONObject>, now: Instant) =
    rows.filter { visibleNearbyTeam(it, now) }.distinctBy { it.text("plan_id") }
        .groupBy { val (lat, lon) = requireNotNull(it.coords()); "nearby:$lat,$lon" }

private fun teamLabel(rows: List<JSONObject>, now: Instant): String {
    val row = rows.singleOrNull() ?: return tr("${rows.size} 支队伍", "${rows.size} teams")
    val age = Duration.between(instant(row.text("sampled_at")), now).toMinutes()
    val subtitle = when {
        age >= 2 -> tr("$age 分钟前更新", "Updated ${age}m ago")
        row.text("location_source") == "member" -> tr("队员位置", "Member location")
        else -> ""
    }
    return listOf(row.text("title"), subtitle).filter { it.isNotEmpty() }.joinToString("\n")
}

@Stable
internal class NearbyTeamState {
    var pins by mutableStateOf<List<MapPin>>(emptyList())
        private set
    var status by mutableStateOf(tr("正在查找附近队伍", "Looking for teams"))
        private set
    var selection by mutableStateOf<List<JSONObject>>(emptyList())
        private set
    private var cells = emptyMap<String, List<JSONObject>>()

    fun select(pinId: String): Boolean {
        val group = cells[pinId] ?: return false
        val now = Instant.now()
        selection = group.filter { visibleNearbyTeam(it, now) }
        return true
    }

    fun close() { selection = emptyList() }

    internal fun update(rows: List<JSONObject>, fix: Boolean, message: String? = null) {
        val now = Instant.now()
        cells = nearbyCells(rows, now)
        pins = cells.map { (id, teams) ->
            MapPin(id, requireNotNull(teams.first().coords()), teamLabel(teams, now), badge = true,
                color = 0xff5856d6.toInt())
        }
        val count = cells.values.sumOf { it.size }
        val scope = if (fix) tr("附近", "Nearby") else tr("地图中心附近", "Near map center")
        status = message ?: if (count == 0) tr("${scope}暂无可加入的队伍", "$scope · No available teams")
            else tr("$scope · $count 支队伍", "$scope · $count teams")
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun rememberNearbyTeams(
    enabled: Boolean,
    viewport: MapViewport?,
    location: LatLon? = null,
    currentPlanId: String? = null,
    onEnter: (planId: String, roomId: String) -> Unit,
): NearbyTeamState {
    val owner = Api.userId?.takeUnless { Api.guest || !enabled }
    val state = remember(owner, currentPlanId) { NearbyTeamState() }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val mapCenter by rememberUpdatedState(viewport?.discoveryCenter())
    val fix by rememberUpdatedState(location?.takeIf { it.valid() })
    LaunchedEffect(lifecycle, state) {
        if (owner == null) return@LaunchedEffect
        lifecycle.repeatOnLifecycle(Lifecycle.State.RESUMED) {
            var previous: LatLon? = null
            var deadline = Instant.MIN
            var rows = emptyList<JSONObject>()
            var error: String? = null
            try {
                while (isActive && Api.userId == owner) {
                    val center = fix ?: mapCenter
                    val now = Instant.now()
                    if (center == null) {
                        rows = emptyList()
                        previous = null
                        error = tr("等待定位或放大地图", "Waiting for location or a closer zoom")
                    } else if (previous == null || metersBetween(previous, center) > 1500 || now >= deadline) {
                        previous = center
                        deadline = now.plusSeconds(12)
                        try {
                            rows = withContext(AccountScope(owner)) { nearbyTeams(center) }
                                .filter { it.text("plan_id") != currentPlanId }
                            error = null
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            rows = emptyList()
                            error = tr("附近队伍加载失败，正在重试", "Retrying nearby teams")
                        }
                    }
                    state.update(rows, fix != null, error)
                    delay(2000)
                }
            } finally {
                state.update(emptyList(), false)
            }
        }
    }
    if (owner != null && state.selection.isNotEmpty()) {
        ModalBottomSheet(onDismissRequest = state::close) {
            LazyColumn(Modifier.navigationBarsPadding(), contentPadding = PaddingValues(18.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp)) {
                item {
                    Text(tr("附近队伍", "Nearby teams"), style = MaterialTheme.typography.titleLarge,
                        fontWeight = FontWeight.Bold)
                }
                items(state.selection, key = { it.text("plan_id") }) { row ->
                    NearbyTeamCard(row) { roomId ->
                        if (owner == Api.userId) {
                            state.close()
                            onEnter(row.getString("plan_id"), roomId)
                        }
                    }
                }
            }
        }
    }
    return state
}
