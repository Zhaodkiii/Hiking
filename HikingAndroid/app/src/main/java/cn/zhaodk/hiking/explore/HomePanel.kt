package cn.zhaodk.hiking.explore

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Map
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.layout.layout
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.tr
import kotlinx.coroutines.flow.first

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
    resetKey: Any,
    header: @Composable () -> Unit,
    content: @Composable (State<Boolean>) -> Unit,
    map: @Composable (Dp, () -> Dp) -> Unit,
) {
    val density = LocalDensity.current
    val bottom = if (searching) 8.dp else 70.dp
    val nav = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val status = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    val ime = WindowInsets.ime
    var headerSize by remember { mutableFloatStateOf(78f) }
    val sheetColor = MaterialTheme.colorScheme.surface
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val height = (maxHeight - status - nav - bottom).value.coerceAtLeast(0f)
        val headerHeight = headerSize.coerceAtMost(height)
        val stops = remember(headerHeight, height) { PanelStops(height, headerHeight) }
        val motion = rememberDrawerMotion(stops, stop.ordinal) { onStop(Stop.entries[it]) }
        val moving = remember(motion, contentState) {
            derivedStateOf { motion.dragging || motion.settling || contentState.isScrollInProgress }
        }
        val nested = drawerScroll(
            motion,
            contentState,
            enabled = !searching || ime.getBottom(density) == 0,
            transferMomentum = !searching,
        )
        // Keep scroll positions across a temporary live-map visit. Only a changed
        // query/filter resets its own list; an interrupted reset is retried when idle.
        var browseKey by remember { mutableStateOf(if (searching) null else resetKey) }
        var searchKey by remember { mutableStateOf(if (searching) resetKey else null) }
        LaunchedEffect(contentState, resetKey) {
            if (resetKey != (if (searching) searchKey else browseKey)) {
                snapshotFlow { moving.value }.first { !it }
                contentState.scrollToItem(0)
                if (searching) searchKey = resetKey else browseKey = resetKey
            }
        }
        LaunchedEffect(stop, contentState) {
            if (stop == Stop.Map && !searching) {
                snapshotFlow { moving.value }.first { !it }
                contentState.scrollToItem(0)
            }
        }

        // Camera framing changes only at detents. Only the two small overlays read live travel.
        val inset = headerHeight + if (stop == Stop.Map) 0f else stops.preview
        val liveInset = remember(motion, headerHeight, bottom, nav) {
            { (headerHeight + motion.travel).dp + bottom + nav }
        }
        val covered by remember(motion, stops) { derivedStateOf { stops.list - motion.travel < 1f } }
        Box(if (covered) Modifier.fillMaxSize().clearAndSetSemantics {} else Modifier.fillMaxSize()) {
            map(inset.dp + bottom + nav, liveInset)
        }
        Spacer(
            Modifier.fillMaxWidth().height(status).graphicsLayer {
                alpha = if (stops.list - motion.travel < 1f) 1f else 0f
            }.background(sheetColor)
        )
        val rowsVisible by remember(motion) { derivedStateOf { motion.travel > 0f } }
        var opened by remember { mutableStateOf(stop != Stop.Map) }
        LaunchedEffect(rowsVisible, stop) {
            if (rowsVisible || stop != Stop.Map) opened = true
        }
        // Neither the header nor the scrolling viewport changes size during a pan.
        Column(
            Modifier.fillMaxSize().padding(top = status)
                .graphicsLayer {
                    val top = (stops.list - motion.travel).coerceAtLeast(0f)
                    val radius = minOf(28f, top).dp
                    translationY = top.dp.toPx()
                    // The bottom edge lies at least one radius below the screen. A uniform
                    // round rect uses Android's fast outline clip instead of a full-size path.
                    shape = RoundedCornerShape(radius)
                    clip = true
                }
                .drawerTouch(motion)
                .background(sheetColor)
                .padding(bottom = bottom + nav)
        ) {
            Column(
                Modifier.fillMaxWidth()
                    .wrapContentHeight(align = Alignment.Top, unbounded = true)
                    .onSizeChanged { headerSize = it.height / density.density }
                    .drawerHandle(motion, contentState)
            ) {
                Box(
                    Modifier.fillMaxWidth().height(26.dp)
                        .semantics {
                            contentDescription = tr("线路面板", "Routes panel")
                            customActions = buildList {
                                if (stop != Stop.List) add(CustomAccessibilityAction(tr("展开", "Expand")) {
                                    onStop(Stop.entries[stop.ordinal + 1])
                                    true
                                })
                                if (stop != Stop.Map) add(CustomAccessibilityAction(tr("收起", "Collapse")) {
                                    onStop(Stop.entries[stop.ordinal - 1])
                                    true
                                })
                            }
                        }
                        .clickable { onStop(Stop.entries[(stop.ordinal + 1) % 3]) },
                    contentAlignment = Alignment.Center,
                ) {
                    Spacer(Modifier.size(36.dp, 5.dp).background(Color.Gray.copy(.45f), CircleShape))
                }
                header()
            }
            if (opened || rowsVisible) {
                Box(Modifier.weight(1f).layout { measurable, constraints ->
                    val child = measurable.measure(constraints)
                    layout(child.width, child.height) {
                        if (rowsVisible) child.placeRelative(0, 0)
                    }
                }.nestedScroll(nested)) { content(moving) }
            }
        }
        // Clip rows under the tab bar even at intermediate detents.
        Spacer(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(bottom + nav)
            .graphicsLayer { translationY = (-motion.travel).coerceAtLeast(0f).dp.toPx() }
            .background(sheetColor))
        val showReturn by remember(motion, stop, searching) {
            derivedStateOf { !searching && stop == Stop.List && !motion.dragging }
        }
        AnimatedVisibility(
            visible = showReturn,
            modifier = Modifier.align(Alignment.BottomCenter).padding(bottom = bottom + nav + 6.dp),
            enter = fadeIn(),
            exit = fadeOut(),
        ) {
            Button(
                { onStop(Stop.Map) },
                colors = ButtonDefaults.buttonColors(containerColor = Color(0xff239c49), contentColor = Color.White),
                elevation = ButtonDefaults.elevatedButtonElevation(),
                modifier = Modifier.height(48.dp),
            ) {
                Icon(Icons.Default.Map, null, Modifier.size(20.dp))
                Spacer(Modifier.width(6.dp))
                Text(tr("地图", "Map"), fontSize = 17.sp)
            }
        }
    }
}
