package cn.zhaodk.hiking.explore

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import androidx.lifecycle.*
import androidx.lifecycle.compose.LocalLifecycleOwner
import cn.zhaodk.hiking.core.*
import java.time.LocalDate
import java.time.LocalTime
import java.time.format.TextStyle
import java.util.Locale
import kotlinx.coroutines.*
import org.json.JSONObject

internal data class Reading(
    val time: String,
    val code: Int,
    val temperature: Int,
    val wind: Double?,
    val rain: Int?,
)

internal data class ForecastDay(
    val date: LocalDate,
    val code: Int,
    val high: Int,
    val low: Int,
    val sunrise: String,
    val sunset: String,
    val current: Reading?,
    val hours: List<Reading>,
)

private fun JSONObject.sample() =
    runCatching {
            Reading(
                LocalTime.parse(getString("time")).toString(),
                getInt("code"),
                getInt("temperature"),
                optDouble("wind_ms").takeIf { it in 0.0..200.0 },
                optInt("rain_percent", -1).takeIf { it in 0..100 },
            )
        }
        .getOrNull()

internal fun parseWeather(page: JSONObject) =
    page
        .rows()
        .mapNotNull { item ->
            runCatching {
                    ForecastDay(
                        LocalDate.parse(item.getString("date")),
                        item.getInt("code"),
                        item.getInt("high"),
                        item.getInt("low"),
                        item.text("sunrise"),
                        item.text("sunset"),
                        item.optJSONObject("current")?.sample(),
                        item.rows("hours").mapNotNull { it.sample() },
                    )
                }
                .getOrNull()
        }
        .distinctBy { it.date }
        .sortedBy { it.date }
        .take(7)

private fun weatherIcon(code: Int) =
    when (code) {
        0 -> Icons.Outlined.WbSunny to tr("晴", "Clear")
        1,
        2 -> Icons.Outlined.WbCloudy to tr("多云", "Partly cloudy")
        3 -> Icons.Outlined.Cloud to tr("阴", "Overcast")
        45,
        48 -> Icons.Outlined.Dehaze to tr("雾", "Fog")
        in 71..77,
        85,
        86 -> Icons.Outlined.AcUnit to tr("雪", "Snow")
        in 95..99 -> Icons.Outlined.Thunderstorm to tr("雷暴", "Thunderstorm")
        else -> Icons.Outlined.WaterDrop to tr("雨", "Rain")
    }

@Composable
internal fun Forecast(id: String) {
    if (id.isBlank()) return
    var retry by remember { mutableIntStateOf(0) }
    var unavailable by remember(id) { mutableStateOf(false) }
    var days by remember(id) { mutableStateOf<List<ForecastDay>>(emptyList()) }
    var chosen by remember(id) { mutableStateOf<LocalDate?>(null) }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(lifecycle, id, retry) {
        val path = "hiking/destinations/$id/forecast/"
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (isActive) {
                try {
                    val page =
                        try {
                            Api.get(path + "?hourly=1")
                        } catch (e: ApiError) {
                            if (e.status !in listOf(400, 422, 503)) throw e
                            Api.get(path)
                        }
                    days = parseWeather(page)
                    unavailable = days.isEmpty()
                } catch (e: ApiError) {
                    unavailable = e.status != 404
                    if (!unavailable) days = emptyList()
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    unavailable = true
                }
                delay(900_000L)
            }
        }
    }
    if (unavailable) {
        TextButton({ retry++ }) { Text(tr("天气暂时不可用，重试", "Weather unavailable. Retry")) }
        return
    }
    val day = days.find { it.date == chosen } ?: days.firstOrNull() ?: return
    val locale = Locale.getDefault()
    Row(Modifier.fillMaxWidth().padding(vertical = 8.dp)) {
        days.forEach { item ->
            val active = item == day
            val text =
                if (active) MaterialTheme.colorScheme.surface
                else MaterialTheme.colorScheme.onSurface
            Box(Modifier.weight(1f), contentAlignment = Alignment.Center) {
                Column(
                    Modifier.clip(RoundedCornerShape(13.dp))
                        .background(
                            if (active) MaterialTheme.colorScheme.onSurface else Color.Transparent
                        )
                        .clickable { chosen = item.date }
                        .padding(horizontal = 4.dp, vertical = 7.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Text(
                        item.date.toString().takeLast(2) + tr("日", ""),
                        fontSize = 16.sp,
                        fontWeight = FontWeight.Bold,
                        color = text,
                    )
                    Text(
                        item.date.dayOfWeek
                            .getDisplayName(TextStyle.SHORT, locale)
                            .removePrefix("周")
                            .removePrefix("星期"),
                        fontSize = 13.sp,
                        color = text,
                        maxLines = 1,
                    )
                }
            }
        }
    }
    val current = day.current
    val code = current?.code ?: day.code
    val icon = weatherIcon(code)
    Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    "${current?.temperature ?: day.high}°",
                    fontSize = 56.sp,
                    fontWeight = FontWeight.Bold,
                    lineHeight = 62.sp,
                )
                Icon(
                    icon.first,
                    icon.second,
                    Modifier.size(48.dp),
                    tint = if (code == 0) Color(0xffffbf04) else Color(0xff5996bd),
                )
            }
            Text("${icon.second}  ${day.low}° – ${day.high}°", fontSize = 17.sp, color = muted())
        }
        Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
            current?.wind?.let {
                Row {
                    Icon(Icons.Outlined.Air, null)
                    Text("  $it m/s")
                }
            }
            if (day.sunrise.isNotEmpty())
                Row {
                    Icon(Icons.Outlined.WbTwilight, tr("日出", "Sunrise"))
                    Text("  ${day.sunrise}")
                }
            if (day.sunset.isNotEmpty())
                Row {
                    Icon(Icons.Outlined.NightsStay, tr("日落", "Sunset"))
                    Text("  ${day.sunset}")
                }
        }
    }
    if (day.hours.isNotEmpty())
        key(day.date) {
            val start =
                day.hours
                    .indexOfLast { current != null && it.time <= current.time }
                    .coerceAtLeast(0)
            LazyRow(
                state = rememberLazyListState(start),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                items(day.hours) { hour ->
                    val info = weatherIcon(hour.code)
                    Column(
                        Modifier.widthIn(min = 46.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                    ) {
                        Text(hour.time, color = muted(), fontSize = 12.sp)
                        Icon(info.first, info.second, tint = pine())
                        Text("${hour.temperature}°", fontWeight = FontWeight.SemiBold)
                        hour.rain?.let { Text("$it%", color = Color(0xff478ac0), fontSize = 12.sp) }
                    }
                }
            }
        }
    val uri = LocalUriHandler.current
    Text(
        tr("地点预报 · 数据来源 Open-Meteo", "Destination forecast · Open-Meteo"),
        Modifier.clickable { uri.openUri("https://open-meteo.com/") },
        color = muted(),
        fontSize = 12.sp,
    )
}
