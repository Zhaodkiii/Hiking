package cn.zhaodk.hiking.social

import android.Manifest.permission.CAMERA
import android.content.Intent
import android.content.pm.PackageManager.PERMISSION_GRANTED
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.Preview
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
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
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.EncodeHintType
import com.google.zxing.LuminanceSource
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.RGBLuminanceSource
import com.google.zxing.common.BitMatrix
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import java.time.*
import java.time.format.DateTimeFormatter
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.*
import org.json.JSONObject

private val teamNumber = Regex("[0-9]{6}")
private val teamLink = Regex("hiking://team/([0-9]{6})", RegexOption.IGNORE_CASE)

internal fun teamInviteCode(text: String): String? {
    val raw = text.trim()
    if (teamNumber.matches(raw)) return raw
    if (raw.startsWith("hiking-team:"))
        return raw.removePrefix("hiking-team:").takeIf(teamNumber::matches)
    return raw.split(Regex("\\s+"))
        .mapNotNull { teamLink.matchEntire(it)?.groupValues?.get(1) }
        .singleOrNull()
}

internal fun teamInviteMatrix(code: String): BitMatrix {
    require(teamNumber.matches(code))
    return QRCodeWriter()
        .encode(
            "hiking://team/$code",
            BarcodeFormat.QR_CODE,
            495,
            495,
            mapOf(
                EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M,
                EncodeHintType.MARGIN to 4,
            ),
        )
}

internal fun decodeTeamQR(source: LuminanceSource): String? {
    val result =
        try {
            QRCodeReader()
                .decode(
                    BinaryBitmap(HybridBinarizer(source)),
                    mapOf(DecodeHintType.TRY_HARDER to true),
                )
        } catch (_: com.google.zxing.ReaderException) {
            return null
        }
    return teamInviteCode(result.text)
}

@Composable
private fun InviteGraphic(code: String) {
    val bitmap =
        remember(code) {
            val matrix = teamInviteMatrix(code)
            val width = matrix.width
            val pixels =
                IntArray(width * width) { index ->
                    if (matrix[index % width, index / width]) android.graphics.Color.BLACK
                    else android.graphics.Color.WHITE
                }
            Bitmap.createBitmap(pixels, width, width, Bitmap.Config.ARGB_8888).asImageBitmap()
        }
    Image(
        bitmap,
        "队伍二维码",
        Modifier.size(252.dp).clip(RoundedCornerShape(18.dp)),
        filterQuality = androidx.compose.ui.graphics.FilterQuality.None,
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun InviteSheet(team: JSONObject, close: () -> Unit, action: (String, String?) -> Unit) {
    val context = LocalContext.current
    val code = team.str("code")
    val until = instant(team.str("code_expires_at"))
    var now by remember { mutableStateOf(Instant.now()) }
    LaunchedEffect(until) {
        while (isActive) {
            now = Instant.now()
            delay(10_000)
        }
    }
    val valid = teamNumber.matches(code) && until != null && until.isAfter(now)
    val stamp = until?.atZone(ZoneId.systemDefault())
    ModalBottomSheet(
        close,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
    ) {
        Column(
            Modifier.fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 24.dp)
                .padding(bottom = 26.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                Text("邀请队友", fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                IconButton(close, Modifier.align(Alignment.CenterEnd)) {
                    Icon(Icons.Outlined.Close, "关闭")
                }
            }
            Text(team.tripName(), fontSize = 22.sp, fontWeight = FontWeight.Bold)
            if (team.str("role") != "leader") Text("仅队长可发出邀请。", color = secondary)
            else if (valid) {
                InviteGraphic(code)
                Text(code, fontSize = 34.sp, fontWeight = FontWeight.Bold, letterSpacing = 4.sp)
                Text(
                    "队长同意后加入 · ${stamp?.format(DateTimeFormatter.ofPattern("HH:mm"))} 前有效",
                    color = secondary,
                    fontSize = 15.sp,
                )
                Button(
                    {
                        if (until?.isAfter(Instant.now()) != true) {
                            now = Instant.now()
                            return@Button
                        }
                        val value =
                            "邀请你加入「${team.tripName()}」\nhiking://team/$code\n队伍码 $code · ${stamp?.format(DateTimeFormatter.ofPattern("M月d日 HH:mm"))} 前有效"
                        context.startActivity(
                            Intent.createChooser(
                                Intent(Intent.ACTION_SEND)
                                    .setType("text/plain")
                                    .putExtra(Intent.EXTRA_TEXT, value),
                                "分享邀请",
                            )
                        )
                    },
                    Modifier.fillMaxWidth().heightIn(min = 50.dp),
                    colors = ButtonDefaults.buttonColors(containerColor = pine),
                ) {
                    Icon(Icons.Outlined.IosShare, null)
                    Text(" 分享邀请", fontSize = 17.sp)
                }
                Row(horizontalArrangement = Arrangement.spacedBy(30.dp)) {
                    TextButton({ action("refresh_code", null) }) { Text("换一个码", color = pine) }
                    TextButton({ action("revoke_code", null) }) {
                        Text("撤销邀请", color = MaterialTheme.colorScheme.error)
                    }
                }
            } else {
                Text(if (code.isEmpty()) "当前没有生效的队伍码" else "队伍码已过期", color = secondary)
                Primary("获取队伍码") { action("refresh_code", null) }
            }
            if (team.rows("requests").isNotEmpty()) {
                HorizontalDivider()
                Text("申请加入 · ${team.rows("requests").size}", fontWeight = FontWeight.Bold)
                team.rows("requests").forEach { entry ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(entry.str("name"), Modifier.weight(1f))
                        TextButton({ action("reject", entry.str("id")) }) { Text("拒绝") }
                        Primary("同意") { action("approve", entry.str("id")) }
                    }
                }
            }
        }
    }
}

@Composable
internal fun TeamScanner(close: () -> Unit, found: (String) -> Unit) {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current
    val finished = remember { AtomicBoolean(false) }
    var permission by remember {
        mutableStateOf(context.checkSelfPermission(CAMERA) == PERMISSION_GRANTED)
    }
    val ask =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
            permission = it
        }
    val scope = rememberCoroutineScope()
    var message by remember { mutableStateOf("") }
    val preview = remember {
        PreviewView(context).apply {
            implementationMode = PreviewView.ImplementationMode.COMPATIBLE
        }
    }
    val gallery =
        rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
            if (uri != null)
                scope.launch {
                    val code =
                        withContext(Dispatchers.IO) {
                            runCatching {
                                    val opts =
                                        BitmapFactory.Options().apply { inJustDecodeBounds = true }
                                    context.contentResolver.openInputStream(uri)?.use {
                                        BitmapFactory.decodeStream(it, null, opts)
                                    }
                                    require(opts.outWidth > 0 && opts.outHeight > 0)
                                    opts.inSampleSize = 1
                                    while (
                                        maxOf(opts.outWidth, opts.outHeight) / opts.inSampleSize >
                                            1800
                                    ) opts.inSampleSize *= 2
                                    opts.inJustDecodeBounds = false
                                    val photo =
                                        checkNotNull(
                                            context.contentResolver.openInputStream(uri)?.use {
                                                BitmapFactory.decodeStream(it, null, opts)
                                            }
                                        )
                                    val w = photo.width
                                    val h = photo.height
                                    val pixels = IntArray(w * h)
                                    try {
                                        photo.getPixels(pixels, 0, w, 0, 0, w, h)
                                    } finally {
                                        photo.recycle()
                                    }
                                    decodeTeamQR(RGBLuminanceSource(w, h, pixels))
                                }
                                .getOrNull()
                        }
                    if (code == null) message = "未识别到有效的队伍码"
                    else if (finished.compareAndSet(false, true)) found(code)
                }
        }
    LaunchedEffect(Unit) { if (!permission) ask.launch(CAMERA) }
    if (permission)
        DisposableEffect(lifecycle) {
            val future = ProcessCameraProvider.getInstance(context)
            val ui = ContextCompat.getMainExecutor(context)
            val worker = Executors.newSingleThreadExecutor()
            val viewfinder =
                Preview.Builder().build().apply { setSurfaceProvider(preview.surfaceProvider) }
            val scan =
                ImageAnalysis.Builder()
                    .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                    .build()
            var camera: ProcessCameraProvider? = null
            val active = AtomicBoolean(true)
            var latest = 0L
            scan.setAnalyzer(worker) { image ->
                try {
                    val now = android.os.SystemClock.elapsedRealtime()
                    if (!active.get() || finished.get() || now - latest < 195) return@setAnalyzer
                    latest = now
                    val plane = image.planes[0]
                    val bytes = ByteArray(plane.buffer.remaining())
                    plane.buffer.get(bytes)
                    val qr =
                        PlanarYUVLuminanceSource(
                            bytes,
                            plane.rowStride,
                            image.height,
                            0,
                            0,
                            image.width,
                            image.height,
                            false,
                        )
                    val code = decodeTeamQR(qr)
                    if (code != null)
                        ui.execute {
                            if (active.get() && finished.compareAndSet(false, true)) found(code)
                        }
                } catch (_: RuntimeException) {
                    /* Drop incomplete camera frames. */
                } finally {
                    image.close()
                }
            }
            future.addListener(
                {
                    if (active.get())
                        try {
                            camera = future.get()
                            camera?.bindToLifecycle(
                                lifecycle,
                                CameraSelector.DEFAULT_BACK_CAMERA,
                                viewfinder,
                                scan,
                            )
                        } catch (_: Exception) {
                            message = "无法启动相机，请从相册选择或输入队伍码"
                        }
                },
                ui,
            )
            onDispose {
                active.set(false)
                scan.clearAnalyzer()
                camera?.unbind(viewfinder, scan)
                worker.shutdown()
            }
        }
    Dialog(close, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(
            Modifier.fillMaxSize()
                .background(MaterialTheme.colorScheme.surface)
                .safeDrawingPadding(),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Bar("扫码加入", close)
            Box(
                Modifier.fillMaxWidth().weight(1f).background(Color.Black),
                contentAlignment = Alignment.Center,
            ) {
                if (permission) {
                    AndroidView(factory = { preview }, modifier = Modifier.fillMaxSize())
                    Box(
                        Modifier.fillMaxWidth(.72f)
                            .aspectRatio(1f)
                            .border(2.dp, Color.White, RoundedCornerShape(24.dp))
                    )
                } else Text("允许使用相机，或选择相册中的队伍二维码。", Modifier.padding(24.dp), color = Color.White)
            }
            Text(
                message.ifBlank { "将队伍二维码放入框内，识别后先查看队伍。" },
                Modifier.padding(14.dp),
                fontSize = 14.sp,
                color = secondary,
            )
            Row {
                TextButton(close) { Text("输入队伍码") }
                TextButton({ gallery.launch("image/*") }) { Text("从相册选择") }
            }
        }
    }
}
