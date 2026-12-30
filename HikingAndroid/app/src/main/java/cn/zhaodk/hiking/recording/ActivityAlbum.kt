package cn.zhaodk.hiking.recording

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts.OpenMultipleDocuments
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.tr
import coil.compose.AsyncImage
import java.io.File
import kotlinx.coroutines.*

// Album photos are stored separately from annotated trail stops. Older Android imports used
// a single unlocated "活动相册" row. Cloud restores used a single "照片" row per attachment.
internal val Mark.albumEntry: Boolean
    get() =
        lat == null &&
            lon == null &&
            segment == null &&
            photos.isNotEmpty() &&
            note.isEmpty() &&
            (category == "album" || title in setOf("活动相册", "Activity photos", "照片"))

internal val Hike.albumPaths: List<String>
    get() = marks.filter { it.albumEntry }.flatMap { it.photos }

internal fun Hike.changeAlbum(path: String, remove: Boolean): Hike {
    val item = marks.firstOrNull { it.albumEntry && path in it.photos } ?: return this
    val index = item.photos.indexOf(path)
    val order = item.photos.indices.filterNot { it == index }.toMutableList()
    if (!remove) order.add(0, index)
    val replacement =
        item.copy(photos = order.map { item.photos[it] }, captures = order.map { item.capture(it) })
    val updated =
        if (remove) {
            marks.mapNotNull {
                if (it.id != item.id) it else replacement.takeIf { order.isNotEmpty() }
            }
        } else {
            // Keep real waypoints at their original positions, including mixed legacy albums.
            val albums =
                (listOf(replacement) + marks.filter { it.albumEntry && it.id != item.id })
                    .iterator()
            marks.map { if (it.albumEntry) albums.next() else it }
        }
    return copy(marks = updated)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ActivityAlbum(hike: Hike, onSaved: (Hike) -> Unit, close: () -> Unit) {
    val context = LocalContext.current
    val store = remember { Store.get(context) }
    val scope = rememberCoroutineScope()
    var job by remember { mutableStateOf<Job?>(null) }
    var stopping by remember { mutableStateOf(false) }
    var remaining by remember { mutableIntStateOf(0) }
    var failures by remember { mutableStateOf<List<Uri>>(emptyList()) }
    var error by remember { mutableStateOf("") }
    var preview by remember { mutableStateOf<String?>(null) }
    val paths = remember(hike.marks) { hike.albumPaths }
    val busy = job != null

    fun save(path: String, remove: Boolean) {
        if (job != null) return
        job =
            scope.launch {
                error = ""
                val updated = hike.changeAlbum(path, remove)
                try {
                    withContext(Dispatchers.IO) {
                        store.updateDetails(updated)
                        if (remove && updated.marks.none { path in it.photos })
                            store.cleanPhotos(listOf(path))
                    }
                    onSaved(updated)
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    error = tr("照片未能保存", "Could not save album")
                } finally {
                    job = null
                }
            }
    }
    fun begin(items: List<Uri>) {
        if (items.isEmpty() || job != null) return
        val limit = (100 - paths.size).coerceAtLeast(0)
        error =
            if (items.size > limit) tr("活动相册最多可保存 100 张照片", "Albums can hold up to 100 photos")
            else ""
        if (limit == 0) return
        val pending = items.take(limit)
        remaining = pending.size
        job =
            scope.launch {
                var current = hike
                try {
                    for (uri in pending) {
                        if (stopping) break
                        ensureActive()
                        try {
                            // Once a copy has been made, commit that photo or clean it before
                            // stopping.
                            val next =
                                withContext(Dispatchers.IO + NonCancellable) {
                                    val file = context.importPhoto(uri)
                                    try {
                                        val entry =
                                            Mark(
                                                title = tr("活动相册", "Activity photos"),
                                                category = "album",
                                                photos = listOf(file.absolutePath),
                                            )
                                        current.copy(marks = current.marks + entry).also {
                                            store.updateDetails(it)
                                        }
                                    } catch (e: Exception) {
                                        file.delete()
                                        throw e
                                    }
                                }
                            current = next
                            onSaved(next)
                        } catch (e: CancellationException) {
                            throw e
                        } catch (_: Exception) {
                            failures = failures + uri
                        }
                        remaining--
                    }
                } finally {
                    remaining = 0
                    job = null
                }
            }
    }
    val picker = rememberLauncherForActivityResult(OpenMultipleDocuments()) { begin(it) }
    val canDismiss by rememberUpdatedState(!busy)
    val state =
        rememberModalBottomSheetState(
            confirmValueChange = { it != SheetValue.Hidden || canDismiss }
        )
    LaunchedEffect(busy) { if (!busy) stopping = false }
    ModalBottomSheet(
        onDismissRequest = { if (!busy) close() },
        sheetState = state,
        containerColor = Color.White,
    ) {
        Column(
            Modifier.fillMaxWidth()
                .heightIn(min = 340.dp)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                Text(
                    tr("活动相册", "Activity photos"),
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                )
                TextButton(
                    onClick = close,
                    enabled = !busy,
                    modifier = Modifier.align(Alignment.CenterEnd),
                ) {
                    Text(tr("完成", "Done"))
                }
            }
            @Composable
            fun addButton(empty: Boolean) {
                Surface(
                    onClick = { picker.launch(arrayOf("image/*")) },
                    enabled = !busy && paths.size < 100,
                    modifier =
                        if (empty) Modifier.fillMaxWidth().height(44.dp)
                        else Modifier.size(64.dp, 82.dp),
                    shape = RoundedCornerShape(if (empty) 22.dp else 9.dp),
                    color = Mist,
                ) {
                    Box(contentAlignment = Alignment.Center) {
                        Icon(Icons.Default.Add, tr("添加照片", "Add photos"))
                    }
                }
            }
            if (paths.isEmpty()) addButton(true)
            else
                LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    item { addButton(false) }
                    itemsIndexed(paths) { index, path ->
                        Column(horizontalAlignment = Alignment.CenterHorizontally) {
                            Box {
                                AsyncImage(
                                    File(path),
                                    tr("查看照片", "Preview photo"),
                                    Modifier.size(94.dp, 82.dp)
                                        .clip(RoundedCornerShape(9.dp))
                                        .background(Mist)
                                        .clickable { preview = path },
                                    contentScale = ContentScale.Crop,
                                )
                                Box(
                                    Modifier.align(Alignment.TopEnd)
                                        .size(44.dp)
                                        .clickable(enabled = !busy) { save(path, true) }
                                        .padding(3.dp),
                                    contentAlignment = Alignment.TopEnd,
                                ) {
                                    Icon(
                                        Icons.Default.Close,
                                        tr("移除照片", "Remove photo"),
                                        Modifier.size(25.dp)
                                            .background(Color.White.copy(.94f), CircleShape)
                                            .padding(5.dp),
                                    )
                                }
                            }
                            Box(
                                Modifier.height(44.dp).width(94.dp).clickable(
                                    enabled = index > 0 && !busy
                                ) {
                                    save(path, false)
                                },
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(
                                    if (index == 0) tr("封面", "Cover") else tr("设为封面", "Set cover"),
                                    Modifier.background(
                                            if (index == 0) Color.Black else Color.Transparent,
                                            CircleShape,
                                        )
                                        .padding(9.dp, 3.dp),
                                    color = if (index == 0) Color.White else Ink,
                                    fontSize = 12.sp,
                                    fontWeight = FontWeight.Medium,
                                )
                            }
                        }
                    }
                }
            if (remaining > 0)
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                    Text(
                        tr("正在导入照片，剩余 ${remaining} 张", "Importing photos · $remaining left"),
                        Modifier.weight(1f),
                        fontSize = 13.sp,
                    )
                    TextButton({ stopping = true }, enabled = !stopping) {
                        Text(tr("取消导入", "Cancel"))
                    }
                }
            if (error != "") Text(error, color = RedStop)
            failures.forEachIndexed { i, uri ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(tr("照片导入失败", "Import failed"), Modifier.weight(1f), color = Muted)
                    TextButton(
                        {
                            failures = failures.toMutableList().apply { removeAt(i) }
                            begin(listOf(uri))
                        },
                        enabled = !busy,
                    ) {
                        Text(tr("重试", "Retry"))
                    }
                    TextButton(
                        { failures = failures.toMutableList().apply { removeAt(i) } },
                        enabled = !busy,
                    ) {
                        Text(tr("移除", "Remove"))
                    }
                }
            }
        }
    }
    preview?.let { PhotoViewer(it) { preview = null } }
}
