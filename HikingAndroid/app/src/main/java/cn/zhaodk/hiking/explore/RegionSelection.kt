package cn.zhaodk.hiking.explore

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.PackageManager
import android.net.Uri
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.tr
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.*
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject

internal fun Context.markLocationRequested() {
    getSharedPreferences("hiking-map", 0).edit().putBoolean("locationRequested", true).apply()
}

private tailrec fun Context.hostActivity(): Activity? =
    when (this) {
        is Activity -> this
        is ContextWrapper -> baseContext.hostActivity()
        else -> null
    }

private fun Context.canEstimateCity(): Boolean {
    if (getSharedPreferences("hiking-map", 0).getBoolean("locationRequested", false)) return false
    val activity = hostActivity() ?: return false
    return listOf(
            Manifest.permission.ACCESS_FINE_LOCATION,
            Manifest.permission.ACCESS_COARSE_LOCATION,
        )
        .none {
            activity.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED ||
                activity.shouldShowRequestPermissionRationale(it)
        }
}

// Never use the backend client. No account header, GPS location, cookies or cached response.
private suspend fun estimateCity() =
    withContext(Dispatchers.IO) {
        val client =
            OkHttpClient.Builder().callTimeout(4, TimeUnit.SECONDS).followRedirects(false).build()
        val request = Request.Builder().url("https://iptrustcheck.com/json?lang=zh").build()
        client.newCall(request).execute().use { response ->
            check(response.code == 200)
            val source = requireNotNull(response.body).source()
            check(!source.request(65537))
            val result = JSONObject(source.readUtf8())
            val point = result.getDouble("latitude") to result.getDouble("longitude")
            val name = result.text("city").trim()
            require(
                name.isNotEmpty() &&
                    point.valid() &&
                    kotlin.math.abs(point.first) < 85 &&
                    point != (0.0 to 0.0)
            )
            name to point
        }
    }

@Composable
internal fun RegionSelection(
    selected: String,
    close: () -> Unit,
    choose: (String, String) -> Unit,
    city: (String, LatLon) -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var rows by remember { mutableStateOf<List<JSONObject>>(emptyList()) }
    var retry by remember { mutableIntStateOf(0) }
    var failed by remember { mutableStateOf(false) }
    var loading by remember { mutableStateOf(true) }
    var estimating by remember { mutableStateOf(false) }
    var consent by remember { mutableStateOf(false) }
    LaunchedEffect(retry) {
        failed = false
        loading = true
        try {
            var next = ""
            val pages = mutableSetOf<String>()
            val all = mutableListOf<JSONObject>()
            do {
                check(pages.add(next))
                val page =
                    Api.get(
                        "hiking/regions/?limit=100" +
                            if (next.isEmpty()) "" else "&cursor=${Uri.encode(next)}"
                    )
                all += page.rows()
                next = page.text("next_cursor")
            } while (next.isNotEmpty())
            rows = all.distinctBy { it.text("region_code") }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            failed = true
        } finally {
            loading = false
        }
    }
    AlertDialog(
        onDismissRequest = close,
        title = { Text(tr("选择地区", "Choose region")) },
        text = {
            LazyColumn(Modifier.heightIn(max = 430.dp)) {
                if (selected.isEmpty() && context.canEstimateCity())
                    item {
                        TextButton({ consent = true }, enabled = !estimating) {
                            Icon(Icons.Outlined.MyLocation, null)
                            Text(tr("用 IP 估算城市", "Estimate city by IP"))
                        }
                        if (estimating) LinearProgressIndicator(Modifier.fillMaxWidth())
                        Text(
                            tr(
                                "仅本次显示附近地图，不改变地区筛选。",
                                "Recenter once without changing the region filter.",
                            ),
                            color = muted(),
                            fontSize = 13.sp,
                        )
                        HorizontalDivider()
                    }
                items(listOf(JSONObject().put("name", tr("全部地区", "All regions"))) + rows) { row ->
                    val code = row.text("region_code")
                    Row(
                        Modifier.fillMaxWidth()
                            .clickable { choose(code, row.text("name")) }
                            .padding(vertical = 15.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(row.text("name"), Modifier.weight(1f))
                        if (code == selected) Icon(Icons.Outlined.Check, null, tint = pine())
                    }
                }
                if (loading) item { LinearProgressIndicator(Modifier.fillMaxWidth()) }
                if (failed) item { TextButton({ retry++ }) { Text(tr("重新加载地区", "Retry")) } }
            }
        },
        confirmButton = { TextButton(close) { Text(tr("关闭", "Close")) } },
    )
    if (consent)
        AlertDialog(
            onDismissRequest = { consent = false },
            title = { Text(tr("允许用 IP 估算城市？", "Estimate your city?")) },
            text = {
                Text(
                    tr(
                        "App 将直连第三方 IP Trust Check，对方会收到你的公网 IP。仅使用城市名称和大致坐标来展示附近地图，不发送 GPS 坐标或账号。结果可能受 VPN 影响。城市数据来自 IP Trust Check 和 DB-IP。",
                        "IP Trust Check will receive your public IP address. This one-time lookup uses the approximate city from IP Trust Check and DB-IP. Your GPS coordinates and account are excluded. A VPN may affect the result.",
                    )
                )
            },
            confirmButton = {
                TextButton({
                    consent = false
                    if (!context.canEstimateCity()) return@TextButton
                    estimating = true
                    scope.launch {
                        try {
                            val (name, point) = estimateCity()
                            if (context.canEstimateCity()) city(name, point)
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            context.message(tr("估算城市失败", "City lookup failed"))
                        } finally {
                            estimating = false
                        }
                    }
                }) {
                    Text(tr("允许本次查询", "Allow once"))
                }
            },
            dismissButton = { TextButton({ consent = false }) { Text(tr("取消", "Cancel")) } },
        )
}
