package cn.zhaodk.hiking

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.lifecycle.*
import androidx.lifecycle.compose.LocalLifecycleOwner

// A covered map keeps its camera and selection, but drops foreground subscriptions,
// sharing leases and back handlers until the covering page has gone away.
private class PageOwner : LifecycleOwner {
    override val lifecycle = LifecycleRegistry(this)
    var covered = false
    fun sync(parent: Lifecycle) {
        lifecycle.currentState =
            if (covered) minOf(parent.currentState, Lifecycle.State.CREATED)
            else parent.currentState
    }
}

@Composable
internal fun MapPage(covered: Boolean, underSheet: Boolean, recording: Boolean, content: @Composable () -> Unit) {
    val parent = LocalLifecycleOwner.current.lifecycle
    val owner = remember(parent) { PageOwner() }
    DisposableEffect(owner) {
        val observer = LifecycleEventObserver { _, _ -> owner.sync(parent) }
        parent.addObserver(observer)
        onDispose {
            parent.removeObserver(observer)
            owner.lifecycle.currentState = Lifecycle.State.DESTROYED
        }
    }
    SideEffect {
        owner.covered = covered
        owner.sync(parent)
    }
    val opacity = remember { Animatable(if (recording) 0f else 1f) }
    LaunchedEffect(Unit) { if (recording) opacity.animateTo(1f, tween(200)) }
    CompositionLocalProvider(LocalLifecycleOwner provides owner) {
        // Keep the same subtree when switching visibility. Move the hidden layer
        // offscreen so an empty area of the top page can't pass touches through.
        Box(
            Modifier.fillMaxSize()
                .graphicsLayer {
                    alpha = if (covered && !underSheet) 0f else opacity.value
                    translationX = if (covered && !underSheet) size.width else 0f
                }
                .then(if (covered) Modifier.clearAndSetSemantics {} else Modifier)
        ) { content() }
    }
}

internal fun retainedPages(tab: String, stack: List<String>): List<String> {
    val pages = listOf(tab) + stack
    var first = pages.lastIndex
    while (first > 0) {
        val page = pages[first]
        if (page != "record" && !page.startsWith("room:") && !page.startsWith("live:")) break
        first--
    }
    return pages.drop(first)
}
