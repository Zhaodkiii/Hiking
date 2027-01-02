package cn.zhaodk.hiking.explore

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Layers
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.unit.dp
import cn.zhaodk.hiking.core.tr

private const val PREFERENCE = "amap_consent_v1"
private const val POLICY = "https://lbs.amap.com/pages/privacy/"

/** A per-install opt-in. No AMap type is instantiated until the user has explicitly accepted. */
internal object MapProvider {
    private var active by mutableStateOf<Boolean?>(null)
    private fun prefs(context: Context) = context.getSharedPreferences("hiking.maps", Context.MODE_PRIVATE)

    @Suppress("DEPRECATION")
    fun configured(context: Context): Boolean {
        val metadata = context.packageManager.getApplicationInfo(context.packageName, PackageManager.GET_META_DATA).metaData
        return !metadata?.getString("com.amap.api.v2.apikey").isNullOrBlank() &&
            Build.SUPPORTED_ABIS.any { it == "arm64-v8a" || it == "armeabi-v7a" }
    }

    fun enabled(context: Context) = active ?: (prefs(context).getBoolean(PREFERENCE, false) && configured(context))

    fun select(context: Context, useAMap: Boolean) {
        val agreed = useAMap && configured(context)
        val wasActive = enabled(context)
        prefs(context).edit().putBoolean(PREFERENCE, agreed).apply()
        active = agreed
        if (wasActive && !agreed) AmapLayer.revoke(context)
    }
}

@Composable
internal fun MapProviderChoice(menu: Boolean = false, onChanged: () -> Unit = {}) {
    val context = LocalContext.current
    val browser = LocalUriHandler.current
    var dialog by remember { mutableStateOf(false) }
    val available = remember(context) { MapProvider.configured(context) }
    val enabled = MapProvider.enabled(context)
    val title = tr("在线地图", "Online maps")
    val provider = if (enabled) tr("高德地图", "AMap") else tr("原生地图", "Original map")
    if (menu) {
        DropdownMenuItem(
            text = { Text("$title · $provider") },
            leadingIcon = { Icon(Icons.Outlined.Layers, null) },
            onClick = { dialog = true },
        )
    } else {
        ListItem(
            modifier = Modifier.clickable { dialog = true },
            headlineContent = { Text(title) },
            trailingContent = { Text("$provider  ›", color = MaterialTheme.colorScheme.primary) },
            colors = ListItemDefaults.colors(containerColor = androidx.compose.ui.graphics.Color.Transparent),
        )
    }
    if (!dialog) return
    AlertDialog(
        onDismissRequest = { dialog = false },
        title = {
            Text(if (enabled) tr("切换到原生地图？", "Use the original map?")
                else tr("使用高德地图？", "Use AMap?"))
        },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (!available) {
                    Text(tr("当前安装包未配置高德地图或设备架构不支持。可继续使用原生地图和离线底图。",
                        "This build has no AMap key or this device is unsupported. Original and offline maps remain available."))
                } else if (enabled) {
                    Text(tr("关闭高德地图并撤回高德 SDK 授权，将使用原有在线底图。已有轨迹和离线底图保留。",
                        "Disable AMap and revoke SDK consent. Use the original online basemaps. Your tracks and offline maps are preserved."))
                } else {
                    AmapDisclosure()
                }
                if (available) TextButton({ browser.openUri(POLICY) }) {
                    Text(tr("高德地图开放平台隐私权政策", "AMap privacy policy"))
                }
            }
        },
        confirmButton = {
            if (available) TextButton({
                MapProvider.select(context, !enabled)
                dialog = false
                onChanged()
            }) {
                Text(if (enabled) tr("切换并撤回授权", "Switch and revoke") else tr("同意并使用", "Agree and use"))
            }
        },
        dismissButton = { TextButton({ dialog = false }) { Text(tr("取消", "Cancel")) } },
    )
}


@Composable
private fun AmapDisclosure() {
    Text(tr(
        "在线底图将由北京高德图强科技有限公司的高德地图 SDK 提供。为展示地图及保障服务安全，SDK 可能处理地图区域、位置信息、设备标识、设备和系统参数、应用信息、IP 地址、网络和传感器信息及服务日志。",
        "AMap SDK from 北京高德图强科技有限公司 may process the viewed area, location, device identifiers, system and app data, IP, network and sensor data and service logs to provide and secure maps.",
    ))
    Text(tr("不会开启高德定位。轨迹与离线底图保持不变。可随时在图层中切回原生地图并撤回授权。",
        "AMap positioning stays off. Tracks and offline maps are unchanged. Switch back in Layers to withdraw consent."))
}

/** Include SDK details before login and in Settings, without constructing the SDK. */
@Composable
internal fun rememberPrivacyPolicy(): () -> Unit {
    var visible by remember { mutableStateOf(false) }
    val browser = LocalUriHandler.current
    if (visible) AlertDialog(
        onDismissRequest = { visible = false },
        title = { Text(tr("隐私政策", "Privacy policy")) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                TextButton({ browser.openUri(cn.zhaodk.hiking.policy) }) {
                    Text(tr("查看《在路上隐私政策》全文", "View the OnTrail privacy policy"))
                }
                Text(tr("第三方 SDK · 可选的高德地图", "Third-party SDK · Optional AMap"),
                    style = MaterialTheme.typography.titleSmall)
                Text(tr("仅在你选择高德地图并另行同意后启用。", "Enabled only after a separate opt-in."))
                AmapDisclosure()
                TextButton({ browser.openUri(POLICY) }) {
                    Text(tr("高德地图开放平台隐私权政策", "AMap privacy policy"))
                }
            }
        },
        confirmButton = { TextButton({ visible = false }) { Text(tr("完成", "Done")) } },
    )
    return { visible = true }
}
