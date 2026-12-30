package cn.zhaodk.hiking.recording

import android.graphics.Bitmap
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.*
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.*
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.pointer.*
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.tr
import java.io.File
import kotlinx.coroutines.*

private val palette =
    listOf(
        Color(0xffff453a),
        Color(0xffff9f0a),
        Color(0xffffd60a),
        Color(0xff30d158),
        Color(0xff64d2ff),
        Color(0xff0a84ff),
        Color(0xffbf5af2),
        Color.White,
        Color.Black,
    )

private fun EditKind.label() =
    when (this) {
        EditKind.Pen -> tr("画笔", "Pen")
        EditKind.Highlight -> tr("荧光笔", "Marker")
        EditKind.Arrow -> tr("箭头", "Arrow")
        EditKind.Circle -> tr("圆圈", "Circle")
        EditKind.Box -> tr("矩形", "Box")
        EditKind.Pixelate -> tr("马赛克", "Pixelate")
        EditKind.Text -> tr("文字", "Text")
        EditKind.Sticker -> tr("贴纸", "Sticker")
        EditKind.Crop -> tr("裁剪", "Crop")
        EditKind.Rotate -> tr("旋转", "Rotate")
        EditKind.Mirror -> tr("镜像", "Mirror")
    }

private fun EditKind.icon(): ImageVector =
    when (this) {
        EditKind.Pen -> Icons.Default.Edit
        EditKind.Highlight -> Icons.Default.Brush
        EditKind.Arrow -> Icons.Default.NorthEast
        EditKind.Circle -> Icons.Default.Circle
        EditKind.Box -> Icons.Default.CropSquare
        EditKind.Pixelate -> Icons.Default.GridOn
        EditKind.Text -> Icons.Default.Title
        EditKind.Sticker -> Icons.Outlined.EmojiEmotions
        EditKind.Crop -> Icons.Default.Crop
        EditKind.Rotate -> Icons.AutoMirrored.Filled.RotateRight
        EditKind.Mirror -> Icons.Default.Flip
    }

@Composable
internal fun PhotoTool(
    icon: ImageVector,
    label: String,
    modifier: Modifier = Modifier,
    selected: Boolean = false,
    enabled: Boolean = true,
    click: () -> Unit,
) {
    val tint = if (!enabled) Color.Gray else if (selected) Leaf else Color.White
    Column(
        modifier
            .widthIn(min = 58.dp)
            .clip(RoundedCornerShape(14.dp))
            .background(if (selected) Color.White.copy(.14f) else Color.Transparent)
            .clickable(enabled = enabled, onClick = click)
            .padding(horizontal = 8.dp, vertical = 7.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Icon(icon, null, Modifier.size(23.dp), tint = tint)
        Text(label, fontSize = 12.sp, color = tint, maxLines = 1)
    }
}

@Composable
internal fun WaypointPhotoEditor(
    path: String,
    crop: Boolean,
    dismiss: () -> Unit,
    accept: (File) -> Unit,
    startSticker: Boolean = false,
) {
    val assets = androidx.compose.ui.platform.LocalContext.current.assets
    val deck = remember(assets) { StickerDeck(assets) }
    val work = remember(path) { PhotoWork(File(path), deck) }
    var stickers by remember(path) { mutableStateOf(startSticker) }
    val scope = rememberCoroutineScope()
    var draft by remember(path) { mutableStateOf<List<PhotoEdit>>(emptyList()) }
    var undone by remember(path) { mutableStateOf<List<PhotoEdit>>(emptyList()) }
    var ready by remember(path) { mutableStateOf(false) }
    var preview by remember(path) { mutableStateOf<Bitmap?>(null) }
    var mode by remember {
        mutableStateOf(
            if (startSticker) EditKind.Sticker else if (crop) EditKind.Crop else EditKind.Pen
        )
    }
    var color by remember { mutableStateOf(palette.first()) }
    var width by remember { mutableFloatStateOf(0.008f) }
    var drawing by remember { mutableStateOf<PhotoEdit?>(null) }
    var region by remember { mutableStateOf<PhotoEdit?>(null) }
    var labelAt by remember { mutableStateOf<UnitPoint?>(null) }
    var label by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var rendering by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    BackHandler(enabled = !busy, onBack = dismiss)

    fun append(layer: PhotoEdit) {
        if (draft.size >= 200) {
            error = tr("已达到图层上限，请保存。", "Layer limit reached.")
            return
        }
        draft = draft + layer
        undone = emptyList()
        region = null
        drawing = null
    }
    LaunchedEffect(work) {
        try {
            draft = withContext(Dispatchers.IO) { work.read() }
            ready = true
        } catch (_: Exception) {
            error = tr("无法读取原始图层，已保留照片。", "Unable to load edit layers. The photo is unchanged.")
        }
    }
    LaunchedEffect(draft, ready) {
        if (!ready) return@LaunchedEffect
        rendering = true
        try {
            preview = withContext(Dispatchers.Default) { work.render(draft, true) }
            error = ""
        } catch (_: Exception) {
            error = tr("无法显示更改，可撤销上一步。", "Could not render the changes. Try undo.")
        } finally {
            rendering = false
        }
    }
    fun save() {
        if (busy || !ready || rendering) return
        busy = true
        val finalLayers = draft + listOfNotNull(region)
        if (finalLayers.size > 200) {
            busy = false
            error = tr("已达到图层上限，请先撤销。", "Undo a layer to continue.")
            return
        }
        scope.launch {
            try {
                val file = withContext(Dispatchers.IO) { work.flatten(finalLayers) }
                accept(file)
            } catch (_: Exception) {
                error = tr("无法处理照片，已保留之前的草稿。", "Could not save. Previous draft kept.")
            } finally {
                busy = false
            }
        }
    }
    Column(
        Modifier.fillMaxSize().background(Color.Black).systemBarsPadding().imePadding(),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Row(
            Modifier.fillMaxWidth().padding(horizontal = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            TextButton(onClick = dismiss, enabled = !busy) {
                Text(tr("取消", "Cancel"), color = Color.White)
            }
            Spacer(Modifier.weight(1f))
            IconButton(
                enabled = !busy && (draft.isNotEmpty() || region != null),
                onClick = {
                    if (region != null) region = null
                    else if (draft.isNotEmpty()) {
                        undone = undone + draft.last()
                        draft = draft.dropLast(1)
                    }
                },
            ) {
                Icon(
                    Icons.AutoMirrored.Filled.Undo,
                    tr("撤销", "Undo"),
                    tint = if (draft.isEmpty() && region == null) Color.Gray else Color.White,
                )
            }
            IconButton(
                enabled = !busy && undone.isNotEmpty(),
                onClick = {
                    if (undone.isNotEmpty()) {
                        draft = draft + undone.last()
                        undone = undone.dropLast(1)
                        region = null
                    }
                },
            ) {
                Icon(
                    Icons.AutoMirrored.Filled.Redo,
                    tr("重做", "Redo"),
                    tint = if (undone.isEmpty()) Color.Gray else Color.White,
                )
            }
            Spacer(Modifier.weight(1f))
            TextButton(onClick = ::save, enabled = ready && !busy && !rendering) {
                Text(tr("完成", "Done"), color = Leaf, fontWeight = FontWeight.Bold)
            }
        }
        if (error.isNotBlank()) Text(error, color = RedStop, modifier = Modifier.padding(12.dp))
        BoxWithConstraints(
            Modifier.fillMaxWidth().weight(1f),
            contentAlignment = Alignment.Center,
        ) {
            val bitmap = preview
            if (bitmap != null) {
                val ratio = bitmap.width.toFloat() / bitmap.height
                val displayWidth = minOf(maxWidth, maxHeight * ratio)
                val displayHeight = displayWidth / ratio
                Box(Modifier.size(displayWidth, displayHeight).clipToBounds()) {
                    Image(
                        bitmap.asImageBitmap(),
                        tr("照片", "Photo"),
                        Modifier.fillMaxSize(),
                        contentScale = ContentScale.FillBounds,
                    )
                    Canvas(
                        Modifier.fillMaxSize().pointerInput(
                            mode,
                            color,
                            width,
                            bitmap,
                            busy,
                            rendering,
                        ) {
                            if (busy || rendering) return@pointerInput
                            fun normal(p: Offset) =
                                UnitPoint(
                                    (p.x / size.width).coerceIn(0f, 1f),
                                    (p.y / size.height).coerceIn(0f, 1f),
                                )
                            awaitEachGesture {
                                val down = awaitFirstDown()
                                val first = normal(down.position)
                                down.consume()
                                val moving = region
                                if (
                                    moving != null &&
                                        (moving.kind == EditKind.Sticker ||
                                            moving.kind == EditKind.Text)
                                ) {
                                    var adjusted: PhotoEdit = moving
                                    var moved = false
                                    while (true) {
                                        val changes = awaitPointerEvent()
                                        if (changes.changes.none { it.pressed }) break
                                        val pan = changes.calculatePan()
                                        val zoom = changes.calculateZoom()
                                        val angle = changes.calculateRotation()
                                        if (pan != Offset.Zero || zoom != 1f || angle != 0f) {
                                            adjusted =
                                                adjusted.moved(
                                                    pan.x / size.width,
                                                    pan.y / size.height,
                                                    zoom,
                                                    angle,
                                                )
                                            region = adjusted
                                            moved = true
                                        }
                                        changes.changes.forEach { it.consume() }
                                    }
                                    if (!moved) {
                                        if (moving.kind == EditKind.Sticker)
                                            region = moving.nextStyle()
                                        else {
                                            label = moving.text
                                            labelAt = moving.points.last()
                                        }
                                    }
                                    return@awaitEachGesture
                                }
                                if (mode == EditKind.Sticker) {
                                    stickers = true
                                    return@awaitEachGesture
                                }
                                if (mode == EditKind.Text) {
                                    label = ""
                                    labelAt = first
                                    return@awaitEachGesture
                                }
                                var buffer = listOf(first)
                                var cancelled = false
                                drawing = PhotoEdit(mode, buffer, color.toArgb(), width)
                                while (true) {
                                    val event = awaitPointerEvent()
                                    val touch = event.changes.firstOrNull { it.id == down.id }
                                    if (
                                        touch == null || touch.isConsumed || event.changes.size > 1
                                    ) {
                                        cancelled = true
                                        break
                                    }
                                    val sample = normal(touch.position)
                                    if (sample != buffer.last()) {
                                        buffer =
                                            if (
                                                mode == EditKind.Pen || mode == EditKind.Highlight
                                            ) {
                                                if (buffer.size < 20000) buffer + sample else buffer
                                            } else listOf(first, sample)
                                        drawing = PhotoEdit(mode, buffer, color.toArgb(), width)
                                    }
                                    touch.consume()
                                    if (!touch.pressed) break
                                }
                                val completed = drawing
                                drawing = null
                                if (!cancelled && completed != null) {
                                    if (mode == EditKind.Crop) {
                                        val bounds = completed.region()
                                        if (bounds.width > .05f && bounds.height > .05f)
                                            region = completed
                                    } else append(completed)
                                }
                            }
                        }
                    ) {
                        val active = drawing ?: region
                        if (active != null)
                            drawIntoCanvas { canvas ->
                                active.paint(canvas.nativeCanvas, size.width, size.height, deck)
                            }
                    }
                }
            }
            if (busy || rendering || !ready && error.isBlank())
                CircularProgressIndicator(color = Color.White)
        }
        if (mode == EditKind.Sticker || (mode == EditKind.Text && region != null)) {
            Column(
                Modifier.fillMaxWidth().padding(horizontal = 14.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                val active = region
                if (active != null) {
                    Text(
                        tr(
                            "单指移动，双指缩放与旋转，轻点切换时钟样式或修改文字",
                            "Drag to move, pinch to resize or rotate. Tap to edit.",
                        ),
                        color = Color.White,
                        fontSize = 13.sp,
                    )
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        IconButton(onClick = { region = null }) {
                            Icon(Icons.Outlined.Delete, tr("删除", "Delete"), tint = Color.White)
                        }
                        Slider(
                            active.scale,
                            { region = active.copy(scale = it) },
                            Modifier.weight(1f),
                            valueRange = .25f..4f,
                        )
                        IconButton(onClick = { append(active) }) {
                            Icon(Icons.Default.Check, tr("应用", "Apply"), tint = Leaf)
                        }
                    }
                } else
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        TextButton(onClick = { stickers = true }) {
                            Text(tr("添加贴纸", "Add sticker"), color = Leaf)
                        }
                        val last = draft.lastOrNull()
                        if (
                            last != null &&
                                (last.kind == EditKind.Text || last.kind == EditKind.Sticker)
                        )
                            TextButton(
                                onClick = {
                                    draft = draft.dropLast(1)
                                    region = last
                                    mode = last.kind
                                }
                            ) {
                                Text(tr("调整上个图层", "Adjust last layer"), color = Color.White)
                            }
                    }
            }
        } else if (mode == EditKind.Crop) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = 54.dp).padding(horizontal = 18.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    tr("拖动框选保留区域", "Drag to choose an area"),
                    color = Color.White,
                    fontSize = 14.sp,
                )
                TextButton(enabled = region != null, onClick = { region?.let { append(it) } }) {
                    Text(tr("应用裁剪", "Apply crop"), color = if (region != null) Leaf else Color.Gray)
                }
            }
        } else if (mode == EditKind.Pixelate) {
            Text(
                tr("拖动框选要打码的区域", "Drag over the area to pixelate"),
                color = Color.White,
                modifier = Modifier.padding(15.dp),
            )
        } else {
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.Default.Circle, null, Modifier.size(8.dp), tint = Color.White)
                Slider(
                    width,
                    { width = it },
                    Modifier.weight(1f).padding(horizontal = 10.dp),
                    valueRange = .003f..0.03f,
                    colors = SliderDefaults.colors(thumbColor = Leaf, activeTrackColor = Leaf),
                )
                Icon(Icons.Default.Circle, null, Modifier.size(18.dp), tint = Color.White)
            }
            Row(
                Modifier.fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 12.dp, vertical = 5.dp),
                horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterHorizontally),
            ) {
                palette.forEach { tone ->
                    Box(
                        Modifier.size(30.dp)
                            .clip(CircleShape)
                            .background(tone)
                            .border(
                                if (tone == color) 3.dp else 1.dp,
                                if (tone == color) Leaf else Color.Gray,
                                CircleShape,
                            )
                            .clickable { color = tone }
                    )
                }
            }
        }
        LazyRow(
            Modifier.fillMaxWidth().padding(vertical = 9.dp),
            contentPadding = PaddingValues(horizontal = 8.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            items(EditKind.entries) { kind ->
                PhotoTool(
                    kind.icon(),
                    kind.label(),
                    selected = mode == kind,
                    enabled = !busy && !rendering,
                ) {
                    region?.let { append(it) }
                    if (kind == EditKind.Rotate || kind == EditKind.Mirror) append(PhotoEdit(kind))
                    else {
                        mode = kind
                        if (kind == EditKind.Sticker) stickers = true
                    }
                }
            }
        }
    }
    if (stickers && ready && !busy)
        StickerPicker(deck, { stickers = false }) {
            region = it
            mode = EditKind.Sticker
            stickers = false
        }
    if (labelAt != null)
        AlertDialog(
            onDismissRequest = { labelAt = null },
            title = { Text(tr("添加文字", "Add text")) },
            text = { OutlinedTextField(label, { label = it.take(120) }, singleLine = true) },
            confirmButton = {
                TextButton(
                    enabled = label.isNotBlank(),
                    onClick = {
                        labelAt?.let {
                            val existing =
                                region?.takeIf { current -> current.kind == EditKind.Text }
                            region =
                                existing?.copy(text = label.trim())
                                    ?: PhotoEdit(
                                        EditKind.Text,
                                        listOf(it),
                                        color.toArgb(),
                                        width,
                                        label.trim(),
                                    )
                        }
                        labelAt = null
                    },
                ) {
                    Text(tr("添加", "Add"))
                }
            },
            dismissButton = {
                TextButton(onClick = { labelAt = null }) { Text(tr("取消", "Cancel")) }
            },
        )
}
