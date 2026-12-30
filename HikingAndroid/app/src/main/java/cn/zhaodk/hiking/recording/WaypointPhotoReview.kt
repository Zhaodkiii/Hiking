package cn.zhaodk.hiking.recording

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.pager.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.*
import androidx.compose.ui.graphics.*
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.*
import androidx.compose.ui.window.*
import cn.zhaodk.hiking.core.tr
import coil.compose.AsyncImage
import java.io.File
import kotlinx.coroutines.*

/** A single draft has up to nine photos. Each accepted edit owns a separate source and recipe. */
@Composable
internal fun WaypointPhotoReview(
    files: List<String>,
    index: Int,
    title: String,
    note: String,
    anchor: Fix?,
    busy: Boolean,
    error: String,
    updateIndex: (Int) -> Unit,
    updateFiles: (ArrayList<String>) -> Unit,
    updateCaption: (String, String) -> Unit,
    camera: () -> Unit,
    gallery: () -> Unit,
    done: () -> Unit,
    close: () -> Unit,
) {
    val pager = rememberPagerState(initialPage = index.coerceIn(files.indices)) { files.size }
    val scope = rememberCoroutineScope()
    val strip = rememberLazyListState()
    val active = pager.currentPage.coerceIn(files.indices)
    val file = files[active]
    val work = remember(file) { PhotoWork(File(file)) }
    var editing by rememberSaveable { mutableStateOf(false) }
    var startSticker by rememberSaveable { mutableStateOf(false) }
    var crop by rememberSaveable { mutableStateOf(false) }
    var caption by rememberSaveable { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }
    var confirmReset by remember { mutableStateOf(false) }
    var restoring by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf("") }
    val blocked = busy || restoring
    LaunchedEffect(active) {
        updateIndex(active)
        strip.animateScrollToItem(active)
    }
    fun replace(newFile: File) {
        val updated = ArrayList(files)
        updated[active] = newFile.absolutePath
        updateFiles(updated)
        work.delete()
        editing = false
    }
    Dialog(
        onDismissRequest = {
            if (!blocked) {
                if (editing) editing = false else close()
            }
        },
        properties =
            DialogProperties(
                usePlatformDefaultWidth = false,
                decorFitsSystemWindows = false,
                dismissOnClickOutside = false,
                dismissOnBackPress = !blocked,
            ),
    ) {
        if (editing) {
            WaypointPhotoEditor(
                file,
                crop,
                { editing = false },
                ::replace,
                startSticker = startSticker,
            )
            return@Dialog
        }
        Column(
            Modifier.fillMaxSize()
                .background(Color.Black)
                .systemBarsPadding()
                .padding(top = 8.dp, bottom = 10.dp),
            verticalArrangement = Arrangement.spacedBy(11.dp),
        ) {
            Box(Modifier.fillMaxWidth().height(44.dp).padding(horizontal = 16.dp)) {
                IconButton(
                    onClick = close,
                    enabled = !blocked,
                    modifier =
                        Modifier.align(Alignment.CenterStart)
                            .size(44.dp)
                            .background(Color.White.copy(.14f), CircleShape),
                ) {
                    Icon(Icons.Default.Close, tr("关闭预览", "Close preview"), tint = Color.White)
                }
                Text(
                    tr("照片预览", "Photo preview"),
                    Modifier.align(Alignment.Center),
                    fontSize = 17.sp,
                    fontWeight = FontWeight.Bold,
                    color = Color.White,
                )
                Text(
                    "${active+1} / ${files.size}",
                    Modifier.align(Alignment.CenterEnd),
                    color = Color.White,
                )
            }
            Box(Modifier.fillMaxWidth().weight(1f)) {
                HorizontalPager(pager, Modifier.fillMaxSize(), userScrollEnabled = !blocked) { page
                    ->
                    if (page in files.indices)
                        AsyncImage(
                            File(files[page]),
                            tr("照片", "Photo"),
                            Modifier.fillMaxSize(),
                            contentScale = ContentScale.Fit,
                        )
                }
                Column(
                    Modifier.fillMaxWidth()
                        .align(Alignment.BottomCenter)
                        .background(
                            Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(.8f)))
                        )
                        .clickable(enabled = !blocked) { caption = true }
                        .padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(7.dp),
                ) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(7.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(Icons.Default.Edit, null, Modifier.size(17.dp), tint = Color.White)
                        Text(
                            title.ifBlank { tr("添加说明", "Add caption") },
                            color = Color.White,
                            fontSize = 17.sp,
                            fontWeight = FontWeight.Bold,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                    if (note.isNotBlank())
                        Text(
                            note,
                            color = Color.White,
                            maxLines = 2,
                            overflow = TextOverflow.Ellipsis,
                        )
                    Text(
                        if (anchor == null) tr("仅保存到活动相册", "Save to activity album only")
                        else
                            tr("拍摄位置", "Captured here") +
                                (anchor.elevation?.let { " · ${it.toInt()} m" } ?: ""),
                        color = Color.White,
                        fontSize = 14.sp,
                    )
                }
                if (blocked)
                    CircularProgressIndicator(Modifier.align(Alignment.Center), color = Leaf)
            }
            if (error.isNotBlank() || problem.isNotBlank())
                Text(
                    error.ifBlank { problem },
                    color = RedStop,
                    modifier = Modifier.padding(horizontal = 16.dp),
                )
            LazyRow(
                Modifier.fillMaxWidth(),
                state = strip,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                contentPadding = PaddingValues(horizontal = 14.dp),
            ) {
                itemsIndexed(files) { i, path ->
                    AsyncImage(
                        File(path),
                        tr("照片", "Photo"),
                        Modifier.size(60.dp)
                            .clip(RoundedCornerShape(11.dp))
                            .border(
                                2.dp,
                                if (active == i) Leaf else Color.Transparent,
                                RoundedCornerShape(11.dp),
                            )
                            .clickable(enabled = !blocked) {
                                scope.launch { pager.animateScrollToPage(i) }
                            },
                        contentScale = ContentScale.Crop,
                    )
                }
                if (files.size < 9)
                    item {
                        Box(
                            Modifier.size(60.dp)
                                .clip(RoundedCornerShape(11.dp))
                                .background(Color.White.copy(.13f))
                                .clickable(enabled = !blocked, onClick = gallery),
                            contentAlignment = Alignment.Center,
                        ) {
                            Icon(Icons.Default.Add, tr("添加照片", "Add photos"), tint = Color.White)
                        }
                    }
            }
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
                PhotoTool(
                    Icons.Outlined.Edit,
                    tr("标注", "Markup"),
                    Modifier.weight(1f),
                    enabled = !blocked,
                ) {
                    startSticker = false
                    crop = false
                    editing = true
                }
                PhotoTool(
                    Icons.Default.Crop,
                    tr("裁剪", "Crop"),
                    Modifier.weight(1f),
                    enabled = !blocked,
                ) {
                    startSticker = false
                    crop = true
                    editing = true
                }
                PhotoTool(
                    Icons.Outlined.EmojiEmotions,
                    tr("贴纸", "Sticker"),
                    Modifier.weight(1f),
                    enabled = !blocked,
                ) {
                    startSticker = true
                    crop = false
                    editing = true
                }
                if (work.edited)
                    PhotoTool(
                        Icons.Default.Restore,
                        tr("还原", "Reset"),
                        Modifier.weight(1f),
                        enabled = !blocked,
                    ) {
                        confirmReset = true
                    }
                PhotoTool(
                    Icons.Outlined.Delete,
                    tr("删除", "Delete"),
                    Modifier.weight(1f),
                    enabled = !blocked,
                ) {
                    confirmDelete = true
                }
            }
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                val available = !blocked && files.size < 9
                Row(
                    Modifier.weight(1f)
                        .height(50.dp)
                        .clip(CircleShape)
                        .background(Color.White.copy(.16f))
                        .alpha(if (available) 1f else 0.4f)
                        .clickable(enabled = available, onClick = camera),
                    horizontalArrangement = Arrangement.Center,
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(
                        Icons.Outlined.CameraAlt,
                        null,
                        tint = Color.White,
                        modifier = Modifier.size(22.dp),
                    )
                    Text(
                        tr(" 继续拍摄", " Camera"),
                        fontSize = 16.sp,
                        fontWeight = FontWeight.Bold,
                        color = Color.White,
                    )
                }
                RecPill(
                    tr("完成（${files.size}）", "Done (${files.size})"),
                    Modifier.weight(1f),
                    !blocked,
                    done,
                )
            }
        }
        if (caption) {
            var name by remember { mutableStateOf(title) }
            var detail by remember { mutableStateOf(note) }
            AlertDialog(
                onDismissRequest = { caption = false },
                title = { Text(tr("添加说明", "Add caption")) },
                text = {
                    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        OutlinedTextField(
                            name,
                            { name = it.take(80) },
                            label = { Text(tr("标记名称", "Marker name")) },
                            singleLine = true,
                        )
                        OutlinedTextField(
                            detail,
                            { detail = it.take(500) },
                            label = { Text(tr("补充说明", "Notes")) },
                            minLines = 2,
                            maxLines = 5,
                        )
                    }
                },
                confirmButton = {
                    TextButton(
                        onClick = {
                            updateCaption(name, detail)
                            caption = false
                        }
                    ) {
                        Text(tr("完成", "Done"))
                    }
                },
                dismissButton = {
                    TextButton(onClick = { caption = false }) { Text(tr("取消", "Cancel")) }
                },
            )
        }
        if (confirmDelete || confirmReset) {
            fun cancel() {
                confirmDelete = false
                confirmReset = false
            }
            AlertDialog(
                onDismissRequest = ::cancel,
                title = {
                    Text(
                        if (confirmDelete) tr("删除当前照片？", "Delete this photo?")
                        else tr("还原为原图？", "Restore the original?")
                    )
                },
                confirmButton = {
                    TextButton(
                        onClick = {
                            if (confirmDelete) {
                                work.delete()
                                updateFiles(ArrayList(files - file))
                            } else {
                                restoring = true
                                scope.launch {
                                    try {
                                        replace(
                                            withContext(Dispatchers.IO) {
                                                work.flatten(emptyList())
                                            }
                                        )
                                    } catch (_: Exception) {
                                        problem = tr("无法还原原图", "Could not restore original")
                                    } finally {
                                        restoring = false
                                    }
                                }
                            }
                            cancel()
                        }
                    ) {
                        Text(
                            if (confirmDelete) tr("删除", "Delete") else tr("还原", "Restore"),
                            color = RedStop,
                        )
                    }
                },
                dismissButton = { TextButton(onClick = ::cancel) { Text(tr("取消", "Cancel")) } },
            )
        }
    }
}
