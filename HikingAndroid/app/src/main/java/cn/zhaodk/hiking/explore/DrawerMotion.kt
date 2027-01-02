package cn.zhaodk.hiking.explore

import androidx.compose.animation.core.*
import androidx.compose.foundation.gestures.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.unit.Velocity
import kotlin.math.abs
import kotlin.math.sqrt
import kotlinx.coroutines.*

/** Same units as HomePanelDrag in Swift. Positive travel opens the sheet, positive dy closes it. */
internal class DrawerDrag(val start: Float) {
    private var raw = if (start < 0f) start / .4f else start

    // Keep the uncompressed distance below zero so reversing a long pull is continuous.
    // Above the upper stop the child owns the excess and spends it first on reversal.
    fun move(dy: Float, limit: Float): Float {
        val next = raw - dy
        raw = next.coerceAtMost(limit)
        return (next - raw).coerceAtLeast(0f)
    }

    val travel get() = if (raw < 0f) (raw * .4f).coerceAtLeast(-52f) else raw
}

internal fun drawerVelocity(speed: Float, remaining: Float): Float =
    if (abs(remaining) <= 1f) 0f else (speed / remaining).coerceIn(-4f, 4f) * remaining

internal val drawerSpring = spring<Float>(
    dampingRatio = 34f / (2f * sqrt(340f)),
    stiffness = 340f,
    visibilityThreshold = .1f,
)

@Stable
internal class DrawerMotion(
    private val scope: CoroutineScope,
    private val density: Float,
    private val onStart: () -> Unit,
    private val onLevel: (Int) -> Unit,
    private var stops: PanelStops,
    private var level: Int,
) {
    var travel by mutableFloatStateOf(stops.at(level))
        private set
    var dragging by mutableStateOf(false)
        private set
    var settling by mutableStateOf(false)
        private set
    private var drag: DrawerDrag? = null
    private var springJob: Job? = null
    private var momentum: Job? = null
    private var paused = false

    // Preserve the visible top when a different header or bottom inset changes the anchors.
    fun update(next: PanelStops, target: Int) {
        if (next === stops && level == target) return
        val shift = next.list - stops.list
        stops = next
        level = target
        drag = null
        dragging = false
        paused = false
        momentum?.cancel()
        travel += shift
        animate(0f)
    }

    fun interrupt() {
        momentum?.cancel()
        if (!settling) return
        springJob?.cancel()
        settling = false
        paused = true
    }

    fun resumeIfTapped() {
        if (paused) {
            paused = false
            animate(0f)
        }
    }

    private fun animate(speed: Float) {
        springJob?.cancel()
        val end = stops.at(level)
        val remaining = end - travel
        if (abs(remaining) < .1f) {
            travel = end
            settling = false
            return
        }
        settling = true
        springJob = scope.launch {
            AnimationState(travel, drawerVelocity(speed, remaining)).animateTo(end, drawerSpring) {
                travel = value.coerceAtMost(stops.list)
            }
            travel = end
            settling = false
        }
    }

    fun move(pixels: Float): Float {
        if (pixels == 0f || (pixels < 0 && travel >= stops.list)) return 0f
        val gesture = drag ?: DrawerDrag(travel).also {
            interrupt()
            paused = false
            drag = it
            dragging = true
            onStart()
        }
        val excess = gesture.move(pixels / density, stops.list)
        travel = gesture.travel
        return (pixels + excess * density).coerceIn(minOf(0f, pixels), maxOf(0f, pixels))
    }

    fun release(pixelsPerSecond: Float, child: ScrollableState? = null): Boolean {
        val gesture = drag ?: return false
        val velocity = pixelsPerSecond / density
        val end = stops.destination(gesture.start, travel, velocity)
        level = stops.levelAt(end)
        drag = null
        dragging = false
        animate(-velocity)
        onLevel(level)
        if (child != null && travel >= stops.list && end == stops.list && velocity < -80f) {
            momentum = scope.launch {
                // Let the child's user-input mutation finish before acquiring its scroll mutex.
                yield()
                child.animateScrollBy(
                    -pixelsPerSecond * .14f,
                    tween(420, easing = CubicBezierEasing(.2f, .6f, .4f, 1f)),
                )
            }
        }
        return true
    }
}

@Composable
internal fun rememberDrawerMotion(stops: PanelStops, level: Int, change: (Int) -> Unit): DrawerMotion {
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current.density
    val focus = LocalFocusManager.current
    val apply by rememberUpdatedState(change)
    val motion = remember(scope, density) {
        DrawerMotion(scope, density, { focus.clearFocus() }, { apply(it) }, stops, level)
    }
    SideEffect { motion.update(stops, level) }
    return motion
}

// Observe down before the child's touch slop, without stealing taps or horizontal carousels.
internal fun Modifier.drawerTouch(motion: DrawerMotion) = pointerInput(motion) {
    awaitEachGesture {
        awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
        motion.interrupt()
        do {
            val event = awaitPointerEvent(PointerEventPass.Final)
        } while (event.changes.any { it.pressed })
        motion.resumeIfTapped()
    }
}

@Composable
internal fun Modifier.drawerHandle(motion: DrawerMotion, child: ScrollableState): Modifier =
    draggable(
        rememberDraggableState { motion.move(it) },
        Orientation.Vertical,
        startDragImmediately = motion.settling,
        onDragStarted = { child.stopScroll() },
        onDragStopped = { motion.release(it) },
    )

@Composable
internal fun drawerScroll(
    motion: DrawerMotion,
    child: ScrollableState,
    enabled: Boolean = true,
    transferMomentum: Boolean = true,
): NestedScrollConnection {
    val canDrag by rememberUpdatedState(enabled)
    return remember(motion, child, transferMomentum) {
        object : NestedScrollConnection {
            override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
                if (source != NestedScrollSource.UserInput || !canDrag) return Offset.Zero
                if (available.y > 0 && child.canScrollBackward) return Offset.Zero
                return Offset(0f, motion.move(available.y))
            }

            override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
                if (source != NestedScrollSource.UserInput || !canDrag || available.y <= 0f)
                    return Offset.Zero
                return Offset(0f, motion.move(available.y))
            }

            override suspend fun onPreFling(available: Velocity): Velocity =
                if (motion.release(available.y, child.takeIf { transferMomentum }))
                    Velocity(0f, available.y)
                else Velocity.Zero
        }
    }
}
