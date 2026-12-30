package cn.zhaodk.hiking.recording

import android.Manifest
import android.app.KeyguardManager
import android.app.PendingIntent
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.MediaStore
import android.service.quicksettings.TileService
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.core.service.quicksettings.PendingIntentActivityWrapper
import androidx.core.service.quicksettings.TileServiceCompat
import androidx.lifecycle.compose.LifecycleResumeEffect
import cn.zhaodk.hiking.core.tr
import java.io.File
import java.util.UUID
import kotlinx.coroutines.*

/**
 * Deliberately isolated from MainActivity. There is no gallery, draft, account or deep link here.
 */
class LockCameraActivity : ComponentActivity() {
    @Suppress("DEPRECATION")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        if (Build.VERSION.SDK_INT < 27) {
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON
            )
        }
        setContent {
            MaterialTheme(colorScheme = darkColorScheme()) {
                LockedViewfinder { finishAndRemoveTask() }
            }
        }
    }

    companion object {
        fun intent(context: Context) =
            Intent(context, LockCameraActivity::class.java).apply {
                flags =
                    Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP or
                        Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS
            }

        fun pending(context: Context): PendingIntent =
            PendingIntent.getActivity(
                context,
                36,
                intent(context),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
    }
}

/** Explicit user placement in Quick Settings. Tapping the tile never dismisses the keyguard. */
class HikingCameraTile : TileService() {
    override fun onClick() {
        super.onClick()
        val target =
            PendingIntentActivityWrapper(
                this,
                36,
                LockCameraActivity.intent(this),
                PendingIntent.FLAG_UPDATE_CURRENT,
                false,
            )
        TileServiceCompat.startActivityAndCollapse(this, target)
    }
}

@Composable
private fun LockCameraActivity.LockedViewfinder(close: () -> Unit) {
    val required = remember {
        if (Build.VERSION.SDK_INT <= 28)
            arrayOf(Manifest.permission.CAMERA, Manifest.permission.WRITE_EXTERNAL_STORAGE)
        else arrayOf(Manifest.permission.CAMERA)
    }
    val keyguard = remember { getSystemService(KeyguardManager::class.java) }
    var locked by remember { mutableStateOf(keyguard.isDeviceLocked) }
    var granted by remember { mutableStateOf(required.all { allowed(it) }) }
    var exposing by remember { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("") }
    val scope = rememberCoroutineScope()
    val permission =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
            granted = required.all { allowed(it) }
        }
    LifecycleResumeEffect(Unit) {
        locked = keyguard.isDeviceLocked
        granted = required.all { allowed(it) }
        onPauseOrDispose {}
    }
    BackHandler { if (!saving && !exposing) close() }
    Box(Modifier.fillMaxSize().background(Color.Black)) {
        if (granted) {
            CameraSurface(
                busy = exposing || saving,
                setBusy = { exposing = it },
                onShutter = { message = "" },
                onPhoto = { file ->
                    saving = true
                    scope.launch {
                        message =
                            try {
                                withContext(Dispatchers.IO + NonCancellable) {
                                    try {
                                        saveLockPhoto(file)
                                    } finally {
                                        file.delete()
                                    }
                                }
                                tr("已保存到照片", "Saved to Photos")
                            } catch (_: Exception) {
                                tr("请解锁并允许添加照片", "Unlock and allow saving photos")
                            } finally {
                                saving = false
                            }
                    }
                },
                onExternal = {},
                locked = true,
            )
            Text(
                message,
                Modifier.align(Alignment.BottomCenter)
                    .navigationBarsPadding()
                    .padding(bottom = 129.dp),
                color = Color.White,
            )
        } else
            Column(
                Modifier.align(Alignment.Center).padding(26.dp),
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(tr("请解锁并在徒步相机中授权相机", "Unlock and allow camera access in Hiking Camera"))
                if (!locked)
                    TextButton(
                        onClick = { if (!keyguard.isDeviceLocked) permission.launch(required) }
                    ) {
                        Text(tr("授权相机", "Grant permission"))
                    }
            }
        if (!saving && !exposing)
            IconButton(
                onClick = close,
                modifier = Modifier.align(Alignment.TopStart).statusBarsPadding().padding(18.dp),
            ) {
                Icon(Icons.Default.Close, tr("关闭相机", "Close camera"), tint = Color.White)
            }
    }
}

@Suppress("DEPRECATION")
private fun Context.saveLockPhoto(file: File) {
    val name = "Hiking_${UUID.randomUUID()}.jpg"
    val values =
        ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, name)
            put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
            if (Build.VERSION.SDK_INT >= 29) {
                put(MediaStore.Images.Media.RELATIVE_PATH, "DCIM/Hiking")
                put(MediaStore.Images.Media.IS_PENDING, 1)
            } else {
                val dir =
                    File(
                        Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DCIM),
                        "Hiking",
                    )
                check(dir.isDirectory || dir.mkdirs())
                put(MediaStore.Images.Media.DATA, File(dir, name).absolutePath)
            }
        }
    val uri =
        requireNotNull(contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values))
    try {
        requireNotNull(contentResolver.openOutputStream(uri)).use { out ->
            file.inputStream().use { input -> check(input.copyTo(out) > 0) }
        }
        if (Build.VERSION.SDK_INT >= 29) {
            val release = ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }
            check(contentResolver.update(uri, release, null, null) == 1)
        }
    } catch (e: Exception) {
        runCatching { contentResolver.delete(uri, null, null) }
        throw e
    }
}
