package cn.zhaodk.hiking

import android.content.Intent
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.math.cos
import kotlin.math.sin

/** Opt-in capture only. Requires an idle Hiking_API35 with the test map preselected. */
@RunWith(AndroidJUnit4::class)
class NativeGesturesTest {
    @Test
    fun nativeZoomAndRotation() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val app = instrumentation.targetContext
        assumeTrue(app.packageName == "cn.zhaodk.DreamHua.local")
        assumeTrue(InstrumentationRegistry.getArguments().getString("mapCapture") == "true")
        val activity = instrumentation.startActivitySync(
            Intent(app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
        val ui = instrumentation.uiAutomation
        SystemClock.sleep(5000)
        val view = activity.window.decorView
        val cx = view.width * .5f
        val cy = view.height * .44f
        fun gesture(zoom: Float, rotation: Float) {
            val pointers = Array(2) { MotionEvent.PointerProperties().apply {
                id = it
                toolType = MotionEvent.TOOL_TYPE_FINGER
            }}
            val down = SystemClock.uptimeMillis()
            fun send(action: Int, count: Int, progress: Float) {
                val coords = Array(count) { index ->
                    val distance = (1 - 2 * index) * cx * .28f * (1 + progress * zoom)
                    MotionEvent.PointerCoords().apply {
                        x = cx + distance * cos(progress * rotation)
                        y = cy + distance * sin(progress * rotation)
                        pressure = 1f
                        size = 1f
                    }
                }
                val event = MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, count, pointers,
                    coords, 0, 0, 1f, 1f, 0, 0, InputDevice.SOURCE_TOUCHSCREEN, 0)
                try { check(ui.injectInputEvent(event, true)) } finally { event.recycle() }
            }
            send(MotionEvent.ACTION_DOWN, 1, 0f)
            send(MotionEvent.ACTION_POINTER_DOWN or 256, 2, 0f)
            for (step in 1..28) {
                SystemClock.sleep(20)
                send(MotionEvent.ACTION_MOVE, 2, step / 28f)
            }
            send(MotionEvent.ACTION_POINTER_UP or 256, 2, 1f)
            send(MotionEvent.ACTION_UP, 1, 1f)
            SystemClock.sleep(1400)
        }
        gesture(1.45f, 0f)
        gesture(0f, 1.1f)
        gesture(-.56f, 0f)
        SystemClock.sleep(1200)
    }
}
