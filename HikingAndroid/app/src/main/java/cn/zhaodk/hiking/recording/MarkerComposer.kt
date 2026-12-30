package cn.zhaodk.hiking.recording

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts.*
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import androidx.compose.ui.window.*
import androidx.core.content.FileProvider
import androidx.exifinterface.media.ExifInterface
import cn.zhaodk.hiking.core.tr
import cn.zhaodk.hiking.explore.MapPin
import coil.compose.AsyncImage
import java.io.File
import java.util.UUID
import kotlin.math.roundToLong
import kotlinx.coroutines.*

private data class Kind(val zh: String, val en: String, val icon: String, val symbol: String)

private val kinds =
    listOf(
        Kind("路标", "Sign", "🚩", "flag.fill"),
        Kind("积水", "Flooding", "💧", "water.waves"),
        Kind("危险", "Danger", "⚠️", "exclamationmark.triangle"),
        Kind("障碍物", "Obstacle", "🪵", "road.lanes"),
        Kind("营地", "Campsite", "⛺️", "tent.fill"),
        Kind("水源", "Water", "⛲️", "spigot.fill"),
        Kind("风景", "View", "🌄", "mountain.2.fill"),
        Kind("野生动物", "Wildlife", "🦌", "pawprint"),
        Kind("泥泞", "Mud", "🥾", "drop"),
        Kind("积雪", "Snow", "❄️", "snowflake"),
        Kind("结冰", "Ice", "🧊", "thermometer.snowflake"),
        Kind("植被茂密", "Overgrown", "🌿", "leaf"),
        Kind("有毒植物", "Toxic plants", "☠️", "allergens"),
        Kind("侵蚀", "Erosion", "🪨", "mountain.2"),
        Kind("野花", "Flowers", "🌼", "camera.macro"),
        Kind("蚊虫", "Insects", "🦟", "ant"),
        Kind("秋叶", "Foliage", "🍁", "leaf.fill"),
    )

internal fun List<Mark>.pins() = mapNotNull { mark ->
    if (mark.lat == null || mark.lon == null) null
    else MapPin(mark.id, mark.lat to mark.lon, mark.title)
}

internal fun Fix?.validForMarker(time: Long): Fix? =
    this?.takeIf { it.valid && time - it.time in -1000L..5000L && it.accuracy in 0.0..100.0 }

internal fun Hike.shutterPosition(): Pair<Int, Long>? {
    val segment = points.lastOrNull()?.segment ?: return null
    var offset = 0.0
    for (i in points.lastIndex downTo 1) {
        if (points[i - 1].segment != segment) break
        offset += points[i].fix.meters(points[i - 1].fix)
    }
    return segment to (offset * 1000).roundToLong()
}

/** Album files never inherit a shutter position. A paused or stale fix cannot anchor a shot. */
internal fun Hike.captureAt(whenMs: Long, current: Fix?): ShotCapture {
    val sample = points.lastOrNull()?.fix.validForMarker(whenMs)
    val location = current.validForMarker(whenMs)
    val position =
        if (
            !complete &&
                pauseReason == null &&
                sample != null &&
                sample.time <= whenMs &&
                location != null &&
                location.meters(sample) <= 20
        )
            shutterPosition()
        else null
    return ShotCapture(whenMs, position?.first, position?.second)
}

private fun ShotCapture.packed() = longArrayOf(time, segment?.toLong() ?: -1L, offsetMm ?: -1L)

private fun LongArray.unpackShot(index: Int): ShotCapture {
    val offset = 3 * index
    return ShotCapture(
        this[offset],
        this[offset + 1].takeIf { it >= 0 }?.toInt(),
        this[offset + 2].takeIf { it >= 0 },
    )
}

private fun Context.photoFile(): File =
    File(File(filesDir, "hiking-photos").apply { mkdirs() }, UUID.randomUUID().toString() + ".jpg")

/** Normalise orientation and strip EXIF location metadata before attachments leave the app. */
internal fun Context.importPhoto(uri: Uri): File {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    contentResolver.openInputStream(uri)!!.use { BitmapFactory.decodeStream(it, null, bounds) }
    require(bounds.outWidth > 0 && bounds.outHeight > 0)
    val options = BitmapFactory.Options().apply { inSampleSize = 1 }
    while (maxOf(bounds.outWidth, bounds.outHeight) / options.inSampleSize > 3200) options
        .inSampleSize *= 2
    val matrix = Matrix()
    runCatching {
        val exif = contentResolver.openInputStream(uri)!!.use { ExifInterface(it) }
        if (exif.isFlipped) matrix.postScale(-1f, 1f)
        matrix.postRotate(exif.rotationDegrees.toFloat())
    }
    val original =
        requireNotNull(
            contentResolver.openInputStream(uri)!!.use {
                BitmapFactory.decodeStream(it, null, options)
            }
        )
    val rotated = Bitmap.createBitmap(original, 0, 0, original.width, original.height, matrix, true)
    if (original !== rotated) original.recycle()
    val file = photoFile()
    return try {
        file.outputStream().buffered().use {
            require(rotated.compress(Bitmap.CompressFormat.JPEG, 92, it))
        }
        file
    } catch (e: Exception) {
        file.delete()
        throw e
    } finally {
        rotated.recycle()
    }
}

@Composable
internal fun MarkerComposer(hike: Hike, current: Fix?, camera: Boolean, close: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var title by rememberSaveable { mutableStateOf("") }
    var note by rememberSaveable { mutableStateOf("") }
    var all by rememberSaveable { mutableStateOf(false) }
    var selection by rememberSaveable { mutableStateOf<List<String>>(emptyList()) }
    var photos by rememberSaveable { mutableStateOf<List<String>>(emptyList()) }
    var shots by rememberSaveable { mutableStateOf(longArrayOf()) }
    var pendingShot by rememberSaveable { mutableStateOf<LongArray?>(null) }
    fun updatePhotos(next: List<String>) {
        // A markup replacement keeps the same index. A removal drops its shutter as well.
        if (next.size < photos.size) {
            shots =
                next
                    .flatMap { shots.unpackShot(photos.indexOf(it)).packed().toList() }
                    .toLongArray()
        }
        photos = next
    }
    var capture by rememberSaveable { mutableStateOf<String?>(null) }
    var showCamera by rememberSaveable { mutableStateOf(camera) }
    var review by rememberSaveable { mutableStateOf(false) }
    var selectionIndex by rememberSaveable { mutableIntStateOf(0) }
    var frozen by rememberSaveable {
        val initial = current.validForMarker(System.currentTimeMillis())
        mutableStateOf(
            initial?.let {
                doubleArrayOf(
                    it.lat,
                    it.lon,
                    it.time.toDouble(),
                    it.accuracy,
                    it.height ?: Double.NaN,
                )
            }
        )
    }
    var cursor by rememberSaveable {
        mutableStateOf(hike.shutterPosition()?.let { longArrayOf(it.first.toLong(), it.second) })
    }
    val anchor =
        frozen?.let { Fix(it[0], it[1], it[2].toLong(), it[3], it[4].takeIf(Double::isFinite)) }
    val position = cursor?.let { it[0].toInt() to it[1] }
    fun freeze(fix: Fix?) {
        frozen =
            fix?.let {
                doubleArrayOf(
                    it.lat,
                    it.lon,
                    it.time.toDouble(),
                    it.accuracy,
                    it.height ?: Double.NaN,
                )
            }
        cursor =
            if (fix != null)
                hike.shutterPosition()?.let { longArrayOf(it.first.toLong(), it.second) }
            else null
    }
    var stamp by rememberSaveable { mutableLongStateOf(System.currentTimeMillis()) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    var discard by remember { mutableStateOf(false) }
    LaunchedEffect(current) {
        if (!camera && anchor == null) {
            freeze(current.validForMarker(System.currentTimeMillis()))
        }
    }
    fun process(items: List<Uri>, original: File? = null) {
        busy = true
        error = ""
        scope.launch {
            try {
                for (uri in items.take(9 - photos.size)) {
                    val file = withContext(Dispatchers.IO) { context.importPhoto(uri) }
                    val shot = if (original != null) pendingShot else null
                    shots += shot ?: ShotCapture(System.currentTimeMillis()).packed()
                    photos = ArrayList(photos + file.absolutePath)
                    selectionIndex = photos.lastIndex
                }
                if (photos.isNotEmpty()) review = true
            } catch (_: Exception) {
                error = tr("无法读取照片，请重新选择。", "Could not read the photo.")
            } finally {
                pendingShot = null
                original?.delete()
                busy = false
            }
        }
    }
    val take =
        rememberLauncherForActivityResult(TakePicture()) { ok ->
            val file = capture?.let(::File)
            capture = null
            if (file != null && ok) process(listOf(Uri.fromFile(file)), file) else file?.delete()
        }
    val gallery =
        rememberLauncherForActivityResult(OpenMultipleDocuments()) { uris ->
            if (camera && photos.isEmpty()) {
                freeze(null)
            }
            if (uris.isNotEmpty()) process(uris)
        }
    fun anchorShutter() {
        val time = System.currentTimeMillis()
        pendingShot = hike.captureAt(time, current).packed()
        if (camera && photos.isEmpty()) {
            stamp = time
            freeze(current.validForMarker(stamp))
        }
    }
    fun shoot() {
        showCamera = true
    }
    fun external() {
        val file = context.photoFile()
        capture = file.absolutePath
        anchorShutter()
        runCatching {
                take.launch(
                    FileProvider.getUriForFile(context, context.packageName + ".files", file)
                )
            }
            .onFailure {
                capture = null
                file.delete()
                error = tr("相机不可用，可从相册选择。", "Camera unavailable. Choose from your library.")
            }
    }

    fun dismiss() {
        if (busy) return
        if (
            photos.isNotEmpty() || title.isNotBlank() || note.isNotBlank() || selection.isNotEmpty()
        )
            discard = true
        else close()
    }
    fun save(album: Boolean) {
        val first = kinds.filter { it.symbol in selection }
        val name =
            title
                .trim()
                .ifBlank { first.joinToString(" · ") { tr(it.zh, it.en) } }
                .ifBlank { tr("沿途照片", "Trail photo") }
        val point = if (album) null else anchor
        if (!album && !camera && point == null) {
            error = tr("尚未取得可用的位置，请等待定位刷新。", "Waiting for a reliable location.")
            return
        }
        val mark =
            Mark(
                title = name,
                note = note.trim(),
                category = first.firstOrNull()?.symbol ?: "camera.fill",
                time = stamp,
                lat = point?.lat,
                lon = point?.lon,
                photos = photos.toList(),
                segment = position?.first.takeIf { point != null },
                offsetMm = position?.second.takeIf { point != null },
                captures = photos.indices.map { shots.unpackShot(it) },
            )
        busy = true
        Recorder.edit(hike.id, mark = mark) { ok ->
            busy = false
            if (ok) close() else error = tr("保存失败，请重试。", "Unable to save. Please try again.")
        }
    }

    if (showCamera) {
        // A camera can stay open through loss of GPS without receiving another fix.
        var positioned by
            remember(current) {
                mutableStateOf(current.validForMarker(System.currentTimeMillis()) != null)
            }
        LaunchedEffect(current) {
            current ?: return@LaunchedEffect
            delay((current.time + 5001 - System.currentTimeMillis()).coerceIn(0L, 6_001L))
            positioned = current.validForMarker(System.currentTimeMillis()) != null
        }
        WaypointCamera(
            if (camera && photos.isEmpty()) positioned else anchor != null,
            ::anchorShutter,
            { photo ->
                showCamera = false
                process(listOf(Uri.fromFile(photo)), photo)
            },
            {
                showCamera = false
                gallery.launch(arrayOf("image/*"))
            },
            {
                showCamera = false
                external()
            },
            {
                showCamera = false
                if (camera && photos.isEmpty()) dismiss()
                else if (photos.isNotEmpty()) review = true
            },
        )
        return
    }
    if (review && photos.isNotEmpty()) {
        WaypointPhotoReview(
            photos,
            selectionIndex,
            title,
            note,
            anchor,
            busy,
            error,
            updateIndex = { selectionIndex = it },
            updateFiles = { updated ->
                updatePhotos(updated)
                if (updated.isEmpty()) {
                    review = false
                    if (camera) {
                        freeze(null)
                        showCamera = true
                    }
                }
            },
            updateCaption = { name, description ->
                title = name
                note = description
            },
            camera = { showCamera = true },
            gallery = { gallery.launch(arrayOf("image/*")) },
            done = { if (camera) save(anchor == null) else review = false },
            close = { review = false },
        )
        return
    }
    RecSheet(if (camera) tr("沿途照片", "Trail photos") else tr("添加标记", "Add marker"), ::dismiss) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Default.NearMe, null, Modifier.size(14.dp), tint = Muted)
            Text(
                if (anchor != null) tr("  当前位置", "  Current location")
                else if (camera) tr("  仅保存到活动相册", "  Save to activity album only")
                else tr("  等待定位", "  Waiting for location"),
                color = Muted,
                fontSize = 14.sp,
            )
        }
        if (!camera) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(
                    if (all) tr("全部标记", "All markers") else tr("常用标记", "Frequent markers"),
                    Modifier.weight(1f),
                    fontWeight = FontWeight.Bold,
                    fontSize = 17.sp,
                )
                TextButton(onClick = { all = !all }) {
                    Text(if (all) tr("收起", "Less") else tr("全部", "All"))
                    Icon(if (all) Icons.Default.ExpandLess else Icons.Default.ChevronRight, null)
                }
            }
            val visible = kinds.filterIndexed { i, k -> i < 8 || all || k.symbol in selection }
            val cols = if (LocalDensity.current.fontScale > 1.3) 2 else 4
            for (row in visible.chunked(cols)) {
                Row {
                    row.forEach { item ->
                        val selected = item.symbol in selection
                        Column(
                            Modifier.weight(1f).clip(RoundedCornerShape(12.dp)).clickable {
                                selection =
                                    ArrayList(
                                        if (selected) selection - item.symbol
                                        else selection + item.symbol
                                    )
                            },
                            horizontalAlignment = Alignment.CenterHorizontally,
                        ) {
                            Box(
                                Modifier.size(60.dp)
                                    .clip(CircleShape)
                                    .background(if (selected) Leaf else Mist),
                                contentAlignment = Alignment.Center,
                            ) {
                                Text(item.icon, fontSize = 29.sp)
                            }
                            Text(
                                tr(item.zh, item.en),
                                fontSize = 12.sp,
                                color = if (selected) Pine else Ink,
                                maxLines = 1,
                            )
                        }
                    }
                    repeat(cols - row.size) { Spacer(Modifier.weight(1f)) }
                }
            }
        }
        if (photos.isNotEmpty())
            LazyRow(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                items(photos) { path ->
                    Box {
                        AsyncImage(
                            File(path),
                            tr("照片", "Photo"),
                            Modifier.size(if (camera) 150.dp else 90.dp)
                                .clip(RoundedCornerShape(12.dp))
                                .clickable {
                                    selectionIndex = photos.indexOf(path)
                                    review = true
                                },
                            contentScale = ContentScale.Crop,
                        )
                        RecTool(
                            Icons.Default.Close,
                            tr("移除", "Remove"),
                            size = 26,
                            modifier = Modifier.align(Alignment.TopEnd),
                        ) {
                            if (!busy) {
                                PhotoWork(File(path)).delete()
                                updatePhotos(ArrayList(photos - path))
                            }
                        }
                    }
                }
            }
        Row(verticalAlignment = Alignment.CenterVertically) {
            TextButton(enabled = !busy && photos.size < 9, onClick = ::shoot) {
                Icon(Icons.Outlined.CameraAlt, null)
                Text(tr(" 拍照", " Camera"))
            }
            TextButton(
                enabled = !busy && photos.size < 9,
                onClick = { gallery.launch(arrayOf("image/*")) },
            ) {
                Icon(Icons.Outlined.PhotoLibrary, null)
                Text(tr(" 相册", " Library"))
            }
            Spacer(Modifier.weight(1f))
            Text("${photos.size}/9", color = Muted)
        }
        OutlinedTextField(
            title,
            { title = it.take(80) },
            Modifier.fillMaxWidth(),
            label = { Text(tr("标记名称", "Marker name")) },
            singleLine = true,
        )
        OutlinedTextField(
            note,
            { note = it.take(500) },
            Modifier.fillMaxWidth(),
            label = { Text(tr("备注", "Notes")) },
            maxLines = 4,
        )
        if (error.isNotEmpty()) Text(error, color = RedStop)
        if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        RecPill(
            if (camera) tr("保存照片", "Save photos") else tr("保存标记", "Save marker"),
            Modifier.fillMaxWidth(),
            !busy &&
                if (camera) photos.isNotEmpty() else title.isNotBlank() || selection.isNotEmpty(),
        ) {
            save(false)
        }
    }
    if (discard)
        AlertDialog(
            onDismissRequest = { discard = false },
            title = { Text(tr("放弃这个标记？", "Discard this marker?")) },
            text = {
                if (photos.isNotEmpty())
                    TextButton(
                        onClick = {
                            discard = false
                            save(true)
                        }
                    ) {
                        Text(tr("放弃标记，保留照片", "Keep photos only"))
                    }
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        photos.forEach { PhotoWork(File(it)).delete() }
                        close()
                    }
                ) {
                    Text(tr("放弃更改", "Discard"), color = RedStop)
                }
            },
            dismissButton = {
                TextButton(onClick = { discard = false }) { Text(tr("继续编辑", "Keep editing")) }
            },
        )
}

@Composable
internal fun MarkDetail(
    mark: Mark,
    close: () -> Unit,
    delete: (() -> Unit)? = null,
    update: ((Mark, (Boolean) -> Unit) -> Unit)? = null,
) {
    var editing by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var issue by remember { mutableStateOf("") }
    var changePhoto by remember { mutableStateOf<String?>(null) }
    fun applyChange(next: Mark, onSuccess: () -> Unit, onFailure: () -> Unit = {}) {
        if (update == null || busy) return
        busy = true
        issue = ""
        update(next) { success ->
            busy = false
            if (success) onSuccess()
            else {
                onFailure()
                issue = tr("无法修改标记，请重试", "Unable to update the marker")
            }
        }
    }
    var preview by remember { mutableStateOf<String?>(null) }
    var confirm by remember { mutableStateOf(false) }
    RecSheet(mark.title, close) {
        Text(dateText(mark.time), color = Muted, fontSize = 13.sp)
        if (mark.lat != null && mark.lon != null) Text("%.5f°, %.5f°".format(mark.lat, mark.lon))
        if (mark.note.isNotBlank()) Text(mark.note)
        LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            items(mark.photos) { file ->
                AsyncImage(
                    File(file),
                    mark.title,
                    Modifier.size(148.dp).clip(RoundedCornerShape(12.dp)).clickable {
                        preview = file
                    },
                    contentScale = ContentScale.Crop,
                )
            }
        }
        if (issue.isNotEmpty()) Text(issue, color = RedStop)
        if (update != null)
            RecRow(Icons.Outlined.Edit, tr("编辑标记", "Edit marker")) { editing = true }
        if (delete != null)
            TextButton(onClick = { confirm = true }, enabled = !busy) {
                Text(tr("删除标记", "Delete marker"), color = RedStop)
            }
    }
    if (confirm && delete != null)
        AlertDialog(
            onDismissRequest = { confirm = false },
            title = { Text(tr("删除标记和附带照片？", "Delete this marker and its photos?")) },
            confirmButton = {
                TextButton(onClick = delete) { Text(tr("删除", "Delete"), color = RedStop) }
            },
            dismissButton = {
                TextButton(onClick = { confirm = false }) { Text(tr("取消", "Cancel")) }
            },
        )
    if (editing) {
        var title by remember { mutableStateOf(mark.title) }
        var note by remember { mutableStateOf(mark.note) }
        AlertDialog(
            onDismissRequest = { if (!busy) editing = false },
            title = { Text(tr("编辑标记", "Edit marker")) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        title,
                        { title = it.take(80) },
                        singleLine = true,
                        label = { Text(tr("标记名称", "Marker name")) },
                    )
                    OutlinedTextField(
                        note,
                        { note = it.take(500) },
                        maxLines = 5,
                        label = { Text(tr("备注", "Notes")) },
                    )
                    if (issue.isNotEmpty()) Text(issue, color = RedStop)
                }
            },
            confirmButton = {
                TextButton(
                    enabled = title.isNotBlank() && !busy,
                    onClick = {
                        applyChange(
                            mark.copy(title = title.trim(), note = note.trim()),
                            { editing = false },
                        )
                    },
                ) {
                    Text(tr("保存", "Save"))
                }
            },
            dismissButton = {
                TextButton(onClick = { editing = false }, enabled = !busy) {
                    Text(tr("取消", "Cancel"))
                }
            },
        )
    }
    preview?.let { path ->
        PhotoViewer(
            path,
            if (update != null) {
                {
                    changePhoto = path
                    preview = null
                }
            } else null,
        ) {
            preview = null
        }
    }
    changePhoto?.let { path ->
        Dialog(
            onDismissRequest = { if (!busy) changePhoto = null },
            properties =
                DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
        ) {
            if (busy)
                Box(
                    Modifier.fillMaxSize().background(Color.Black),
                    contentAlignment = Alignment.Center,
                ) {
                    CircularProgressIndicator(color = Leaf)
                }
            else
                WaypointPhotoEditor(
                    path,
                    false,
                    { changePhoto = null },
                    { result ->
                        val routes = mark.photos.map { if (it == path) result.absolutePath else it }
                        applyChange(
                            mark.copy(photos = routes),
                            { changePhoto = null },
                            {
                                PhotoWork(result).delete()
                                changePhoto = null
                            },
                        )
                    },
                )
        }
    }
}

@Composable
internal fun PhotoViewer(file: String, edit: (() -> Unit)? = null, close: () -> Unit) {
    Dialog(
        onDismissRequest = close,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Box(Modifier.fillMaxSize().background(Color.Black)) {
            var zoom by remember { mutableFloatStateOf(1f) }
            var shift by remember { mutableStateOf(Offset.Zero) }
            AsyncImage(
                File(file),
                tr("照片", "Photo"),
                Modifier.fillMaxSize()
                    .graphicsLayer {
                        scaleX = zoom
                        scaleY = zoom
                        translationX = shift.x
                        translationY = shift.y
                    }
                    .pointerInput(Unit) {
                        detectTapGestures(
                            onDoubleTap = {
                                zoom = if (zoom > 1f) 1f else 2.5f
                                shift = Offset.Zero
                            }
                        )
                    }
                    .pointerInput(Unit) {
                        detectTransformGestures { _, pan, factor, _ ->
                            zoom = (zoom * factor).coerceIn(1f, 6f)
                            val dx = size.width * (zoom - 1) / 2
                            val dy = size.height * (zoom - 1) / 2
                            shift =
                                Offset(
                                    (shift.x + pan.x).coerceIn(-dx, dx),
                                    (shift.y + pan.y).coerceIn(-dy, dy),
                                )
                        }
                    },
                contentScale = ContentScale.Fit,
            )
            if (edit != null)
                RecTool(
                    Icons.Outlined.Edit,
                    tr("标注", "Markup"),
                    modifier =
                        Modifier.align(Alignment.BottomEnd).navigationBarsPadding().padding(16.dp),
                    action = edit,
                )
            RecTool(
                Icons.Default.Close,
                tr("关闭", "Close"),
                modifier = Modifier.align(Alignment.TopEnd).statusBarsPadding().padding(16.dp),
                action = close,
            )
        }
    }
}
