package cn.zhaodk.hiking.recording

import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.hardware.camera2.CameraCharacteristics as Specs
import android.hardware.camera2.CaptureRequest as Request
import android.hardware.camera2.params.RggbChannelVector
import androidx.camera.camera2.interop.Camera2CameraControl
import androidx.camera.camera2.interop.Camera2CameraInfo
import androidx.camera.camera2.interop.CaptureRequestOptions
import androidx.camera.camera2.interop.ExperimentalCamera2Interop
import androidx.camera.core.Camera
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.*
import androidx.core.content.ContextCompat
import cn.zhaodk.hiking.core.tr
import java.util.Locale
import kotlin.math.*

internal data class ManualCamera(
    val ev: Int = 0,
    val iso: Int? = null,
    val shutterNs: Long? = null,
    val focus: Float? = null,
    val kelvin: Int? = null,
    val lock: Boolean = false,
    val grid: Boolean = false,
    val level: Boolean = false,
)

internal data class CameraLimits(
    val ev: IntRange,
    val step: Float,
    val iso: IntRange?,
    val shutter: LongRange?,
    val near: Float,
    val white: Boolean,
    val aeLock: Boolean,
)

@androidx.annotation.OptIn(ExperimentalCamera2Interop::class)
internal fun Camera.limits(): CameraLimits {
    val device = Camera2CameraInfo.from(cameraInfo)
    val exposure = cameraInfo.exposureState
    val ev = exposure.exposureCompensationRange
    val features =
        device.getCameraCharacteristic(Specs.REQUEST_AVAILABLE_CAPABILITIES) ?: intArrayOf()
    val sensor = Specs.REQUEST_AVAILABLE_CAPABILITIES_MANUAL_SENSOR in features
    val sensitivity = device.getCameraCharacteristic(Specs.SENSOR_INFO_SENSITIVITY_RANGE)
    val time = device.getCameraCharacteristic(Specs.SENSOR_INFO_EXPOSURE_TIME_RANGE)
    val manual = sensor && sensitivity != null && time != null
    val af = device.getCameraCharacteristic(Specs.CONTROL_AF_AVAILABLE_MODES) ?: intArrayOf()
    val awb = device.getCameraCharacteristic(Specs.CONTROL_AWB_AVAILABLE_MODES) ?: intArrayOf()
    return CameraLimits(
        ev.lower..ev.upper,
        exposure.exposureCompensationStep.toFloat(),
        sensitivity?.takeIf { manual }?.let { it.lower..it.upper },
        time?.takeIf { manual }?.let { it.lower..it.upper },
        if (Request.CONTROL_AF_MODE_OFF in af)
            device.getCameraCharacteristic(Specs.LENS_INFO_MINIMUM_FOCUS_DISTANCE) ?: 0f
        else 0f,
        Specs.REQUEST_AVAILABLE_CAPABILITIES_MANUAL_POST_PROCESSING in features &&
            Request.CONTROL_AWB_MODE_OFF in awb,
        device.getCameraCharacteristic(Specs.CONTROL_AE_LOCK_AVAILABLE) == true,
    )
}

/** Initial daylight estimates. Camera2 takes red and blue gains relative to the two green sites. */
internal fun temperatureGains(kelvin: Int): Pair<Float, Float> {
    val ratio = kelvin.coerceIn(2500, 9000) / 5000f
    return (1.9f * ratio.pow(.75f)).coerceIn(1f, 4f) to (1.55f / ratio.pow(.92f)).coerceIn(1f, 4f)
}

internal fun shutterAt(range: LongRange, fraction: Float): Long {
    val min = ln(range.first.toDouble())
    val max = ln(range.last.toDouble())
    return exp(min + (max - min) * fraction.coerceIn(0f, 1f)).roundToLong().coerceIn(range)
}

@androidx.annotation.OptIn(ExperimentalCamera2Interop::class)
@Composable
internal fun ApplyCameraParameters(
    camera: Camera,
    controls: ManualCamera,
    limits: CameraLimits,
    failed: () -> Unit,
) {
    val executor = ContextCompat.getMainExecutor(LocalContext.current)
    val onFailure by rememberUpdatedState(failed)
    DisposableEffect(camera, controls) {
        var current = true
        runCatching {
                val options = CaptureRequestOptions.Builder()
                if (controls.iso != null && controls.shutterNs != null) {
                    options
                        .setCaptureRequestOption(
                            Request.CONTROL_AE_MODE,
                            Request.CONTROL_AE_MODE_OFF,
                        )
                        .setCaptureRequestOption(Request.SENSOR_EXPOSURE_TIME, controls.shutterNs)
                        .setCaptureRequestOption(Request.SENSOR_SENSITIVITY, controls.iso)
                } else {
                    if (limits.aeLock && controls.lock)
                        options.setCaptureRequestOption(Request.CONTROL_AE_LOCK, true)
                    if (controls.ev != 0)
                        options.setCaptureRequestOption(
                            Request.CONTROL_AE_EXPOSURE_COMPENSATION,
                            controls.ev,
                        )
                }
                controls.focus?.let {
                    options
                        .setCaptureRequestOption(
                            Request.CONTROL_AF_MODE,
                            Request.CONTROL_AF_MODE_OFF,
                        )
                        .setCaptureRequestOption(Request.LENS_FOCUS_DISTANCE, it)
                }
                controls.kelvin?.let {
                    val (red, blue) = temperatureGains(it)
                    options
                        .setCaptureRequestOption(
                            Request.CONTROL_AWB_MODE,
                            Request.CONTROL_AWB_MODE_OFF,
                        )
                        .setCaptureRequestOption(
                            Request.COLOR_CORRECTION_MODE,
                            Request.COLOR_CORRECTION_MODE_TRANSFORM_MATRIX,
                        )
                        .setCaptureRequestOption(
                            Request.COLOR_CORRECTION_GAINS,
                            RggbChannelVector(red, 1f, 1f, blue),
                        )
                }
                val task =
                    Camera2CameraControl.from(camera.cameraControl)
                        .setCaptureRequestOptions(options.build())
                task.addListener(
                    { if (current && runCatching { task.get() }.isFailure) onFailure() },
                    executor,
                )
            }
            .onFailure { onFailure() }
        onDispose { current = false }
    }
}

@Composable
internal fun CameraAids(grid: Boolean, level: Boolean) {
    val context = LocalContext.current
    var angle by remember { mutableFloatStateOf(90f) }
    DisposableEffect(level) {
        val manager = context.getSystemService(SensorManager::class.java)
        val listener =
            object : SensorEventListener {
                override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

                override fun onSensorChanged(event: SensorEvent) {
                    val x = event.values[0]
                    val y = event.values[1]
                    angle =
                        if (hypot(x, y) < 2f) 90f
                        else Math.toDegrees(atan2(x, y).toDouble()).toFloat() % 90f
                    if (angle > 45) angle -= 90
                    if (angle < -45) angle += 90
                }
            }
        if (level) {
            val sensor =
                manager.getDefaultSensor(Sensor.TYPE_GRAVITY)
                    ?: manager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
            if (sensor != null)
                manager.registerListener(listener, sensor, SensorManager.SENSOR_DELAY_UI)
        }
        onDispose { manager.unregisterListener(listener) }
    }
    Canvas(Modifier.fillMaxSize()) {
        if (grid)
            for (i in 1..2) {
                val col = size.width * i / 3
                val row = size.height * i / 3
                drawLine(
                    Color.White.copy(.55f),
                    Offset(col, 0f),
                    Offset(col, size.height),
                    1.dp.toPx(),
                )
                drawLine(
                    Color.White.copy(.55f),
                    Offset(0f, row),
                    Offset(size.width, row),
                    1.dp.toPx(),
                )
            }
        if (level && abs(angle) < 15) {
            fun bar(length: Float, color: Color, w: Float) {
                val radius = Offset(length / 2, 0f)
                drawLine(color, center - radius, center + radius, w)
            }
            bar(78.dp.toPx(), Color.White.copy(.7f), 1.dp.toPx())
            rotate(angle) {
                bar(44.dp.toPx(), if (abs(angle) < 1) Color.Yellow else Color.White, 2.dp.toPx())
            }
        }
    }
}

@Composable
internal fun ManualPanel(
    value: ManualCamera,
    limits: CameraLimits,
    modifier: Modifier,
    update: (ManualCamera) -> Unit,
) {
    Column(
        modifier
            .background(Color.Black.copy(.82f), RoundedCornerShape(18.dp))
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 18.dp, vertical = 8.dp)
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(tr("手动参数", "Manual controls"), color = Color.White, modifier = Modifier.weight(1f))
            TextButton(onClick = { update(ManualCamera()) }) {
                Text(tr("恢复自动", "Reset"), color = Color.Yellow)
            }
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            Checkbox(value.grid, { update(value.copy(grid = it)) })
            Text(tr("网格", "Grid"), color = Color.White)
            Checkbox(value.level, { update(value.copy(level = it)) })
            Text(tr("水平仪", "Level"), color = Color.White)
        }
        if (limits.ev.last > limits.ev.first) {
            Text(
                "EV " + String.format(Locale.ROOT, "%+.1f", value.ev * limits.step),
                color = Color.White,
            )
            Slider(
                value.ev.toFloat(),
                {
                    update(
                        value.copy(ev = it.roundToInt(), iso = null, shutterNs = null, lock = false)
                    )
                },
                valueRange = limits.ev.first.toFloat()..limits.ev.last.toFloat(),
            )
        }
        if (limits.iso != null && limits.shutter != null) {
            val iso = value.iso ?: 100.coerceIn(limits.iso)
            val time = value.shutterNs ?: 10_000_000L.coerceIn(limits.shutter)
            if (limits.iso.first < limits.iso.last) {
                Text("ISO " + (value.iso?.toString() ?: tr("自动", "Auto")), color = Color.White)
                Slider(
                    iso.toFloat(),
                    {
                        update(
                            value.copy(
                                ev = 0,
                                iso = it.roundToInt(),
                                shutterNs = time,
                                lock = false,
                            )
                        )
                    },
                    valueRange = limits.iso.first.toFloat()..limits.iso.last.toFloat(),
                )
            }
            if (limits.shutter.first < limits.shutter.last) {
                val min = ln(limits.shutter.first.toDouble())
                val max = ln(limits.shutter.last.toDouble())
                Text(
                    tr("快门 ", "Shutter ") +
                        (value.shutterNs?.let { String.format(Locale.ROOT, "%.4g s", it / 1e9) }
                            ?: tr("自动", "Auto")),
                    color = Color.White,
                )
                Slider(
                    ((ln(time.toDouble()) - min) / (max - min)).toFloat(),
                    {
                        update(
                            value.copy(
                                ev = 0,
                                iso = iso,
                                shutterNs = shutterAt(limits.shutter, it),
                                lock = false,
                            )
                        )
                    },
                )
            }
        }
        if (limits.near > 0) {
            Text(
                tr("对焦位置 ", "Focus ") +
                    (value.focus?.let { "${(it/limits.near*100).roundToInt()}%" }
                        ?: tr("自动", "Auto")),
                color = Color.White,
            )
            Slider(
                value.focus ?: 0f,
                { update(value.copy(focus = it, lock = false)) },
                valueRange = 0f..limits.near,
            )
        }
        if (limits.white) {
            Text(
                tr("色温 ", "Temperature ") + (value.kelvin?.let { "$it K" } ?: tr("自动", "Auto")),
                color = Color.White,
            )
            Slider(
                (value.kelvin ?: 5000).toFloat(),
                { update(value.copy(kelvin = it.roundToInt())) },
                valueRange = 2500f..9000f,
            )
        }
    }
}
