package cn.zhaodk.hiking.explore

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import cn.zhaodk.hiking.core.tr
import kotlinx.coroutines.*

internal fun rasterError(error: Throwable) =
    if (error is ReferenceInUse)
        tr("录制或草稿正在使用此版本，请先结束录制。", "Finish the recording that uses this version first.")
    else tr("操作失败，请检查可用空间及底图格式。", "Check available space and the map format.")

@Composable
internal fun RouteBasemap(
    route: Route,
    store: RouteStore,
    lines: List<List<LatLon>>,
    changed: (Boolean) -> Unit,
) {
    val context = LocalContext.current
    val file = remember(route.version) { store.raster(route.version) }
    val scope = rememberCoroutineScope()
    var revision by remember { mutableIntStateOf(0) }
    var deleting by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    val available = remember(revision, file) { file.isFile }
    val coverage by
        produceState<TileCoverage?>(null, revision, file, lines) {
            value = null
            if (available) value = rasterCoverage(file, lines)
        }
    fun replace(uri: Uri?) {
        if (busy) return
        busy = true
        scope.launch {
            try {
                store.replaceRaster(route, uri)
                revision++
                changed(uri != null)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                context.message(rasterError(e))
            } finally {
                busy = false
            }
        }
    }
    val choose =
        rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            if (uri != null) replace(uri)
        }
    HorizontalDivider()
    Text(tr("线路底图 · MBTiles", "Basemap · MBTiles"), style = MaterialTheme.typography.titleMedium)
    if (available) {
        Text(
            android.text.format.Formatter.formatFileSize(context, file.length()) +
                " · " +
                when (coverage) {
                    TileCoverage.Full -> tr("线路中心线各级瓦片齐全", "All centerline tiles present")
                    TileCoverage.Partial -> tr("仅覆盖部分路段或层级", "Partial route or zoom coverage")
                    TileCoverage.Missing -> tr("未覆盖这条线路", "Does not cover this route")
                    TileCoverage.Unknown -> tr("覆盖范围未知", "Coverage unknown")
                    null -> tr("正在核对覆盖范围…", "Checking coverage…")
                }
        )
    }
    if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
    Row {
        TextButton({ choose.launch(arrayOf("*/*")) }, enabled = !busy) {
            Text(if (available) tr("替换底图", "Replace") else tr("导入底图", "Import basemap"))
        }
        if (available)
            TextButton({ deleting = true }, enabled = !busy) {
                Text(tr("移除底图", "Remove"), color = MaterialTheme.colorScheme.error)
            }
    }
    if (deleting)
        AlertDialog(
            onDismissRequest = { deleting = false },
            title = { Text(tr("移除此线路的底图？", "Remove this basemap?")) },
            dismissButton = { TextButton({ deleting = false }) { Text(tr("取消", "Cancel")) } },
            confirmButton = {
                TextButton({
                    deleting = false
                    replace(null)
                }) {
                    Text(tr("移除", "Remove"))
                }
            },
        )
}
