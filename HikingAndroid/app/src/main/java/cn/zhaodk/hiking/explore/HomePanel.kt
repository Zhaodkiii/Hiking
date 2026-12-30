package cn.zhaodk.hiking.explore

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.tr

internal enum class Stop {
    Map,
    Preview,
    List,
}

@Composable
internal fun HomePanel(
    stop: Stop,
    onStop: (Stop) -> Unit,
    searching: Boolean,
    contentState: LazyListState,
    header: @Composable () -> Unit,
    content: @Composable () -> Unit,
    map: @Composable (Dp) -> Unit,
) {
    val density = LocalDensity.current
    val focus = LocalFocusManager.current
    val bottom = if (searching) 8.dp else 70.dp
    val nav = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val status = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    var headerSize by remember { mutableFloatStateOf(78f) }
    val sheetColor = MaterialTheme.colorScheme.surface
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val height = (maxHeight - status - nav - bottom).value
        val headerHeight = headerSize.coerceAtMost(height.coerceAtLeast(0f))
        val stops = remember(headerHeight, height) { PanelStops(height, headerHeight) }
        val target =
            when (stop) {
                Stop.Map -> 0f
                Stop.Preview -> stops.preview
                Stop.List -> stops.list
            }
        var drag by remember(stops) { mutableStateOf<Float?>(null) }
        val animated by
            animateFloatAsState(
                drag ?: target,
                if (drag == null) spring(.91f, 500f) else androidx.compose.animation.core.snap(),
                label = "Panel travel",
            )
        val y = drag ?: animated
        val panelHeight = (headerHeight + y).dp + bottom + nav
        fun move(delta: Float): Float {
            val current = drag ?: animated
            val next = (current - delta / density.density).coerceIn(0f, stops.list)
            if (current != next) {
                focus.clearFocus()
                drag = next
            }
            return (current - next) * density.density
        }
        fun release(velocity: Float) {
            val distance = drag ?: return
            val destination = stops.destination(target, distance, velocity / density.density)
            onStop(
                when (destination) {
                    0f -> Stop.Map
                    stops.list -> Stop.List
                    else -> Stop.Preview
                }
            )
            drag = null
        }
        val consume by rememberUpdatedState<(Float) -> Float>(::move)
        val finish by rememberUpdatedState<(Float) -> Unit>(::release)
        val nested =
            remember(contentState, stops) {
                object : NestedScrollConnection {
                    override fun onPreScroll(
                        available: Offset,
                        source: NestedScrollSource,
                    ): Offset {
                        if (source != NestedScrollSource.UserInput || available.y == 0f)
                            return Offset.Zero
                        if (available.y > 0 && contentState.canScrollBackward) return Offset.Zero
                        return Offset(0f, consume(available.y))
                    }

                    override fun onPostScroll(
                        consumed: Offset,
                        available: Offset,
                        source: NestedScrollSource,
                    ): Offset {
                        if (source != NestedScrollSource.UserInput || available.y <= 0f)
                            return Offset.Zero
                        return Offset(0f, consume(available.y))
                    }

                    override suspend fun onPreFling(available: Velocity): Velocity {
                        if (drag == null) return Velocity.Zero
                        finish(available.y)
                        return Velocity(0f, available.y)
                    }
                }
            }
        map(panelHeight)
        Surface(
            modifier = Modifier.fillMaxWidth().height(panelHeight).align(Alignment.BottomCenter),
            shape =
                RoundedCornerShape(
                    topStart = minOf(28.dp, (maxHeight - panelHeight - status).coerceAtLeast(0.dp)),
                    topEnd = minOf(28.dp, (maxHeight - panelHeight - status).coerceAtLeast(0.dp)),
                ),
            color = sheetColor,
            shadowElevation = 0.dp,
        ) {
            Column(Modifier.padding(bottom = bottom + nav)) {
                Column(
                    Modifier.fillMaxWidth()
                        .wrapContentHeight(align = Alignment.Top, unbounded = true)
                        .onSizeChanged { headerSize = it.height / density.density }
                        .draggable(
                            rememberDraggableState { consume(it) },
                            Orientation.Vertical,
                            onDragStopped = { finish(it) },
                        )
                ) {
                    Box(
                        Modifier.fillMaxWidth()
                            .height(26.dp)
                            .semantics { contentDescription = tr("线路面板", "Routes panel") }
                            .clickable {
                                onStop(
                                    if (stop == Stop.Map) Stop.Preview
                                    else if (stop == Stop.Preview) Stop.List else Stop.Map
                                )
                            },
                        contentAlignment = Alignment.Center,
                    ) {
                        Spacer(
                            Modifier.size(36.dp, 5.dp)
                                .background(Color.Gray.copy(.45f), CircleShape)
                        )
                    }
                    header()
                }
                Box(Modifier.weight(1f).nestedScroll(nested)) { content() }
            }
        }
    }
}
