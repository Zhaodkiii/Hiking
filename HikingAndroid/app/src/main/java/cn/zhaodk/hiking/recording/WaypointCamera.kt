package cn.zhaodk.hiking.recording

import android.Manifest
import android.content.Intent
import android.net.Uri
import android.provider.Settings
import android.view.KeyEvent
import android.view.Surface
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.*
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.foundation.*
import androidx.compose.foundation.gestures.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.*
import androidx.compose.ui.focus.*
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.*
import androidx.compose.ui.input.key.*
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.*
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.*
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.*
import cn.zhaodk.hiking.core.tr
import java.io.File
import java.util.Locale
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.delay

/** Lifecycle-owned photo-only capture. No microphone or background camera access. */
@Composable
internal fun WaypointCamera(
    positioned: Boolean,
    onShutter: () -> Unit,
    onPhoto: (File) -> Unit,
    onGallery: () -> Unit,
    onExternal: () -> Unit,
    onBack: () -> Unit,
) {
    val context = LocalContext.current
    var allowed by remember { mutableStateOf(context.allowed(Manifest.permission.CAMERA)) }
    var asked by rememberSaveable { mutableStateOf(false) }
    var exposing by remember { mutableStateOf(false) }
    val permission =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
            allowed = it
        }
    LaunchedEffect(Unit) {
        if (!allowed && !asked) {
            asked = true
            permission.launch(Manifest.permission.CAMERA)
        }
    }
    LifecycleResumeEffect(Unit) {
        allowed = context.allowed(Manifest.permission.CAMERA)
        onPauseOrDispose {}
    }
    Dialog(
        onDismissRequest = { if (!exposing) onBack() },
        properties =
            DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
    ) {
        Box(Modifier.fillMaxSize().background(Color.Black)) {
            if (allowed) {
                CameraSurface(exposing, { exposing = it }, onShutter, onPhoto, onExternal)
            } else {
                Column(
                    Modifier.align(Alignment.Center).padding(30.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(14.dp),
                ) {
                    Icon(Icons.Outlined.CameraAlt, null, Modifier.size(50.dp), tint = Color.White)
                    Text(
                        tr("需要相机权限", "Camera access required"),
                        color = Color.White,
                        fontWeight = FontWeight.Bold,
                    )
                    Text(
                        tr("也可从相册添加照片", "You can also add photos from your library"),
                        color = Color.LightGray,
                    )
                    TextButton(
                        onClick = {
                            context.startActivity(
                                Intent(
                                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                    Uri.parse("package:${context.packageName}"),
                                )
                            )
                        }
                    ) {
                        Text(tr("去设置", "Settings"), color = Leaf)
                    }
                }
            }
            if (!exposing) {
                CameraTool(
                    Icons.Default.Close,
                    tr("关闭", "Close"),
                    modifier =
                        Modifier.align(Alignment.TopStart).statusBarsPadding().padding(20.dp),
                    click = onBack,
                )
                CameraTool(
                    Icons.Outlined.PhotoLibrary,
                    tr("从相册选择", "Choose photos"),
                    modifier =
                        Modifier.align(Alignment.BottomStart)
                            .navigationBarsPadding()
                            .padding(start = 25.dp, bottom = 49.dp),
                    click = onGallery,
                )
            }
            if (!positioned) {
                Text(
                    tr("尚未定位，照片仅保存到活动相册", "No position yet. Photos will be saved in the album."),
                    Modifier.align(Alignment.BottomCenter)
                        .navigationBarsPadding()
                        .padding(horizontal = 15.dp, vertical = 7.dp),
                    color = Color.White,
                    fontSize = 12.sp,
                )
            }
        }
    }
}

@Composable
private fun CameraTool(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    title: String,
    modifier: Modifier = Modifier,
    color: Color = Color.White,
    click: () -> Unit,
) {
    IconButton(
        onClick = click,
        modifier = modifier.size(44.dp).background(Color.Black.copy(.48f), CircleShape),
    ) {
        Icon(icon, title, tint = color, modifier = Modifier.size(23.dp))
    }
}

@Composable
internal fun CameraSurface(
    busy: Boolean,
    setBusy: (Boolean) -> Unit,
    onShutter: () -> Unit,
    onPhoto: (File) -> Unit,
    onExternal: () -> Unit,
    locked: Boolean = false,
) {
    val context = LocalContext.current
    val owner = androidx.lifecycle.compose.LocalLifecycleOwner.current
    val executor = remember(context) { ContextCompat.getMainExecutor(context) }
    val preview = remember {
        PreviewView(context).apply {
            implementationMode = PreviewView.ImplementationMode.COMPATIBLE
            scaleType = PreviewView.ScaleType.FILL_CENTER
        }
    }
    val focusRequester = remember { FocusRequester() }
    var provider by remember { mutableStateOf<ProcessCameraProvider?>(null) }
    var bound by remember { mutableStateOf<Camera?>(null) }
    var capture by remember { mutableStateOf<ImageCapture?>(null) }
    var front by rememberSaveable { mutableStateOf(false) }
    var canFlip by remember { mutableStateOf(false) }
    var torch by remember { mutableStateOf(false) }
    var flash by remember { mutableStateOf(false) }
    var zoom by remember { mutableFloatStateOf(1f) }
    var low by remember { mutableFloatStateOf(1f) }
    var high by remember { mutableFloatStateOf(1f) }
    var failure by remember { mutableStateOf("") }
    var unavailable by remember { mutableStateOf(false) }
    var cursor by remember { mutableStateOf<Offset?>(null) }
    var pending by remember { mutableStateOf<File?>(null) }
    var living by remember { mutableStateOf(true) }
    val onTaken by rememberUpdatedState(onPhoto)
    val shutter by rememberUpdatedState(onShutter)
    DisposableEffect(context) {
        living = true
        val future = ProcessCameraProvider.getInstance(context)
        future.addListener(
            {
                if (living)
                    runCatching { future.get() }
                        .onSuccess { provider = it }
                        .onFailure { unavailable = true }
            },
            executor,
        )
        onDispose { living = false }
    }
    DisposableEffect(owner, provider, front) {
        val source = provider
        val surface =
            Preview.Builder().build().also { it.surfaceProvider = preview.surfaceProvider }
        val photo =
            ImageCapture.Builder()
                .setCaptureMode(ImageCapture.CAPTURE_MODE_MINIMIZE_LATENCY)
                .build()
        var used: Camera? = null
        if (source != null) {
            runCatching {
                    val back = source.hasCamera(CameraSelector.DEFAULT_BACK_CAMERA)
                    val selfie = source.hasCamera(CameraSelector.DEFAULT_FRONT_CAMERA)
                    canFlip = back && selfie
                    require(back || selfie)
                    val camera =
                        source.bindToLifecycle(
                            owner,
                            if ((front || !back) && selfie) CameraSelector.DEFAULT_FRONT_CAMERA
                            else CameraSelector.DEFAULT_BACK_CAMERA,
                            surface,
                            photo,
                        )
                    used = camera
                    bound = camera
                    capture = photo
                    val state = camera.cameraInfo.zoomState.value
                    low = state?.minZoomRatio ?: 1f
                    high = state?.maxZoomRatio ?: 1f
                    zoom = state?.zoomRatio ?: 1f
                    flash = false
                    torch = false
                    unavailable = false
                }
                .onFailure { unavailable = true }
        }
        onDispose {
            used?.cameraControl?.enableTorch(false)
            source?.unbind(surface, photo)
            bound = null
            capture = null
        }
    }
    val camera = bound
    var controls by remember(camera) { mutableStateOf(ManualCamera()) }
    var manual by remember(camera) { mutableStateOf(false) }
    val limits =
        remember(camera, locked) {
            if (locked) null else runCatching { camera?.limits() }.getOrNull()
        }
    if (camera != null && limits != null)
        ApplyCameraParameters(camera, controls, limits) {
            if (controls != ManualCamera()) {
                controls = ManualCamera()
                failure = tr("无法应用参数，已恢复自动", "Manual settings unavailable. Auto restored.")
            }
        }
    fun zoomTo(ratio: Float) {
        val target = ratio.coerceIn(low, high)
        bound?.cameraControl?.setZoomRatio(target)
        zoom = target
    }
    fun shoot() {
        val photo = capture ?: return
        if (busy || !living || pending != null) return
        val output = File(context.cacheDir, "camera-${java.util.UUID.randomUUID()}.jpg")
        photo.targetRotation =
            when (preview.display?.rotation) {
                Surface.ROTATION_90 -> Surface.ROTATION_90
                Surface.ROTATION_180 -> Surface.ROTATION_180
                Surface.ROTATION_270 -> Surface.ROTATION_270
                else -> Surface.ROTATION_0
            }
        photo.flashMode = if (flash) ImageCapture.FLASH_MODE_ON else ImageCapture.FLASH_MODE_OFF
        val options = ImageCapture.OutputFileOptions.Builder(output).build()
        pending = output
        setBusy(true)
        failure = ""
        shutter()
        val callback =
            object : ImageCapture.OnImageSavedCallback {
                override fun onImageSaved(result: ImageCapture.OutputFileResults) {
                    if (!living || pending != output) {
                        output.delete()
                        return
                    }
                    pending = null
                    setBusy(false)
                    onTaken(output)
                }

                override fun onError(exception: ImageCaptureException) {
                    output.delete()
                    if (!living || pending != output) return
                    pending = null
                    setBusy(false)
                    failure = tr("拍摄失败，请重试。", "Could not capture the photo.")
                }
            }
        runCatching { photo.takePicture(options, executor, callback) }
            .onFailure {
                output.delete()
                pending = null
                setBusy(false)
                failure = tr("拍摄失败，请重试。", "Could not capture the photo.")
            }
    }
    LaunchedEffect(pending) {
        val output = pending ?: return@LaunchedEffect
        delay(12_000)
        if (pending == output) {
            pending = null
            output.delete()
            setBusy(false)
            failure = tr("拍照超时，请重新拍摄。", "Capture timed out. Try again.")
        }
    }
    LaunchedEffect(cursor, controls.lock) {
        if (cursor != null && !controls.lock) {
            delay(1400)
            cursor = null
        }
    }
    LaunchedEffect(failure) {
        if (failure.isNotBlank()) {
            delay(3000)
            failure = ""
        }
    }
    val action by rememberUpdatedState(::shoot)
    LaunchedEffect(camera) { if (camera != null) focusRequester.requestFocus() }
    Box(
        Modifier.fillMaxSize()
            .focusRequester(focusRequester)
            .onKeyEvent { key ->
                if (
                    key.nativeKeyEvent.keyCode in
                        setOf(
                            KeyEvent.KEYCODE_CAMERA,
                            KeyEvent.KEYCODE_VOLUME_UP,
                            KeyEvent.KEYCODE_VOLUME_DOWN,
                        )
                ) {
                    if (key.nativeKeyEvent.action == KeyEvent.ACTION_UP) action()
                    true
                } else false
            }
            .focusable()
    ) {
        AndroidView(factory = { preview }, modifier = Modifier.fillMaxSize())
        Box(
            Modifier.fillMaxSize()
                .background(
                    Brush.verticalGradient(
                        listOf(
                            Color.Black.copy(.48f),
                            Color.Transparent,
                            Color.Transparent,
                            Color.Black.copy(.75f),
                        )
                    )
                )
                .pointerInput(camera, busy) {
                    if (camera == null || busy) return@pointerInput
                    detectTapGestures(
                        onLongPress = { tap ->
                            if (!locked) {
                                val target = preview.meteringPointFactory.createPoint(tap.x, tap.y)
                                val metering =
                                    FocusMeteringAction.Builder(target).disableAutoCancel().build()
                                if (camera.cameraInfo.isFocusMeteringSupported(metering)) {
                                    controls =
                                        controls.copy(
                                            lock = true,
                                            focus = null,
                                            iso = null,
                                            shutterNs = null,
                                        )
                                    camera.cameraControl.startFocusAndMetering(metering)
                                    cursor = tap
                                }
                            }
                        },
                        onTap = { tap ->
                            controls = controls.copy(lock = false, focus = null)
                            val target = preview.meteringPointFactory.createPoint(tap.x, tap.y)
                            val metering =
                                FocusMeteringAction.Builder(
                                        target,
                                        FocusMeteringAction.FLAG_AF or FocusMeteringAction.FLAG_AE,
                                    )
                                    .setAutoCancelDuration(3, TimeUnit.SECONDS)
                                    .build()
                            runCatching { camera.cameraControl.startFocusAndMetering(metering) }
                            cursor = tap
                        },
                        onDoubleTap = { zoomTo(if (zoom > 1.2f) 1f else 2f) },
                    )
                }
                .pointerInput(camera, busy) {
                    if (camera != null && !busy)
                        detectTransformGestures { _, _, change, _ -> zoomTo(zoom * change) }
                }
        )
        if (controls.grid || controls.level) CameraAids(controls.grid, controls.level)
        if (controls.lock)
            Text(
                if (limits?.aeLock == true) tr("AE/AF 已锁定", "AE/AF Lock")
                else tr("已锁定焦点", "Focus locked"),
                Modifier.align(Alignment.TopCenter).statusBarsPadding().padding(top = 88.dp),
                color = Color.Yellow,
                fontWeight = FontWeight.Bold,
            )
        cursor?.let {
            Box(
                Modifier.offset {
                        IntOffset(
                            it.x.roundToInt() - 34.dp.roundToPx(),
                            it.y.roundToInt() - 34.dp.roundToPx(),
                        )
                    }
                    .size(68.dp)
                    .border(1.5.dp, Color.Yellow, RoundedCornerShape(4.dp))
            )
        }
        when {
            unavailable ->
                Column(
                    Modifier.align(Alignment.Center),
                    horizontalAlignment = Alignment.CenterHorizontally,
                ) {
                    Text(
                        if (locked) tr("无法启动相机", "Camera unavailable")
                        else
                            tr(
                                "相机暂不可用，可从相册添加照片",
                                "Camera unavailable. Choose an image from your library.",
                            ),
                        color = Color.White,
                    )
                    if (!locked)
                        TextButton(onClick = onExternal) {
                            Text(tr("使用系统相机", "Use system camera"), color = Leaf)
                        }
                }
            camera == null || busy ->
                CircularProgressIndicator(Modifier.align(Alignment.Center), color = Color.White)
            else -> {
                val hasFlash = camera.cameraInfo.hasFlashUnit()
                if (!locked) {
                    Row(
                        Modifier.align(Alignment.TopCenter)
                            .statusBarsPadding()
                            .padding(top = 20.dp),
                        horizontalArrangement = Arrangement.spacedBy(9.dp),
                    ) {
                        if (limits != null)
                            CameraTool(
                                Icons.Default.Tune,
                                tr("手动参数", "Manual controls"),
                                color =
                                    if (manual || controls != ManualCamera()) Color.Yellow
                                    else Color.White,
                            ) {
                                manual = !manual
                            }
                        if (hasFlash)
                            CameraTool(
                                if (flash) Icons.Default.FlashOn else Icons.Default.FlashOff,
                                tr("闪光灯", "Flash"),
                                color = if (flash) Color.Yellow else Color.White,
                            ) {
                                if (torch) {
                                    camera.cameraControl.enableTorch(false)
                                    torch = false
                                }
                                if (!flash)
                                    controls =
                                        controls.copy(iso = null, shutterNs = null, lock = false)
                                flash = !flash
                            }
                        if (hasFlash)
                            CameraTool(
                                if (torch) Icons.Default.FlashlightOn
                                else Icons.Default.FlashlightOff,
                                tr("补光灯", "Torch"),
                                color = if (torch) Color.Yellow else Color.White,
                            ) {
                                if (flash) flash = false
                                torch = !torch
                                camera.cameraControl.enableTorch(torch)
                            }
                    }
                }
                if (manual && limits != null)
                    ManualPanel(
                        controls,
                        limits,
                        Modifier.align(Alignment.Center)
                            .padding(horizontal = 22.dp)
                            .fillMaxWidth()
                            .fillMaxHeight(.48f),
                    ) { next ->
                        if (next.iso != null) flash = false
                        if (controls.lock && !next.lock || next == ManualCamera()) {
                            cursor = null
                            camera.cameraControl.cancelFocusAndMetering()
                        }
                        controls = next
                    }
                if (canFlip && !locked)
                    CameraTool(
                        Icons.Outlined.Cameraswitch,
                        tr("切换前后摄像头", "Switch cameras"),
                        modifier =
                            Modifier.align(Alignment.TopEnd).statusBarsPadding().padding(20.dp),
                    ) {
                        front = !front
                    }
                Column(
                    Modifier.align(Alignment.BottomCenter)
                        .navigationBarsPadding()
                        .padding(bottom = 35.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(16.dp),
                ) {
                    if (failure.isNotBlank()) Text(failure, color = Color.White)
                    if (high > low && !locked) {
                        val presets =
                            (listOf(low, 1f, 2f, 3f, 5f) + listOf(high).filter { it < 2f })
                                .filter { it in low..high }
                                .distinct()
                                .sorted()
                        val active = presets.minByOrNull { abs(it - zoom) }
                        Row(Modifier.background(Color.Black.copy(.5f), CircleShape).padding(4.dp)) {
                            for (preset in presets) {
                                val chosen = preset == active
                                Box(
                                    Modifier.size(43.dp)
                                        .clip(CircleShape)
                                        .background(
                                            if (chosen) Color.White.copy(.18f)
                                            else Color.Transparent
                                        )
                                        .clickable { zoomTo(preset) },
                                    contentAlignment = Alignment.Center,
                                ) {
                                    val number = if (chosen) zoom else preset
                                    val text =
                                        String.format(Locale.ROOT, "%.1f", number)
                                            .removeSuffix(".0")
                                    Text(
                                        text + if (chosen) "×" else "",
                                        fontWeight = FontWeight.Bold,
                                        fontSize = 13.sp,
                                        color = if (chosen) Color.Yellow else Color.White,
                                    )
                                }
                            }
                        }
                    }
                    val label =
                        if (locked) tr("拍照", "Take photo") else tr("拍摄沿途照片", "Take a trail photo")
                    Box(
                        Modifier.size(72.dp)
                            .clip(CircleShape)
                            .border(3.dp, Color.White, CircleShape)
                            .clickable(onClick = ::shoot)
                            .semantics {
                                contentDescription = label
                                role = Role.Button
                            }
                            .padding(6.dp)
                            .background(Color.White, CircleShape)
                    )
                }
            }
        }
    }
}
