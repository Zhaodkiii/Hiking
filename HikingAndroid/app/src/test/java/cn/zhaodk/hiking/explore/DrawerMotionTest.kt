package cn.zhaodk.hiking.explore

import androidx.compose.animation.core.TargetBasedAnimation
import androidx.compose.animation.core.VectorConverter
import androidx.compose.runtime.BroadcastFrameClock
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.*
import org.junit.Test

class DrawerMotionTest {
    private val stops = PanelStops(800f, 78f)

    @Test fun resistanceIsReversibleEvenAfterHittingCap() {
        val drag = DrawerDrag(0f)
        drag.move(50f, stops.list)
        assertEquals(-20f, drag.travel, .001f)
        drag.move(130f, stops.list)
        assertEquals(-52f, drag.travel, .001f)
        drag.move(-80f, stops.list)
        assertEquals(-40f, drag.travel, .001f)
        val resumed = DrawerDrag(drag.travel)
        resumed.move(-105f, stops.list)
        assertEquals(5f, resumed.travel, .001f)
    }

    @Test fun crossingUpperStopSpendsOnlyRemainderOnRows() {
        val drag = DrawerDrag(stops.preview)
        assertEquals(0f, drag.move(-100f, stops.list), .001f)
        assertEquals(48f, drag.move(-300f, stops.list), .001f)
        assertEquals(stops.list, drag.travel, .001f)
        // The list consumes its own 48 first. The drawer receives only the excess.
        drag.move(17f, stops.list)
        assertEquals(stops.list - 17f, drag.travel, .001f)
        assertEquals(3f, drag.move(-20f, stops.list), .001f)
    }

    @Test fun signedSpringSpeedUsesRemainingDistance() {
        assertEquals(200f, drawerVelocity(1300f, 50f), .001f)
        assertEquals(-200f, drawerVelocity(-1300f, -50f), .001f)
        assertEquals(-23f, drawerVelocity(-23f, 50f), .001f)
        assertEquals(0f, drawerVelocity(1300f, 1f), .001f)
    }

    @Test fun liveCardsDisambiguateHorizontalSwipesAndFastShortPulls() {
        assertTrue(expandLiveCards(20f, -35f))
        assertFalse(expandLiveCards(30f, -35f))
        assertFalse(expandLiveCards(0f, -34f))
        assertTrue(dismissVisitorCard(49f, -200f))
        assertTrue(dismissVisitorCard(25f, 650f))
        assertFalse(dismissVisitorCard(48f, 300f))
    }

    @Test fun frameCadenceDoesNotChangeTrajectory() {
        val spring = TargetBasedAnimation(drawerSpring, Float.VectorConverter, 192f, stops.preview,
            initialVelocity = drawerVelocity(1200f, stops.preview - 192f))
        for (hz in listOf(60, 90, 120)) {
            val samples = (0..hz).map { spring.getValueFromNanos(it * 1_000_000_000L / hz) }
            assertTrue(samples[1] > samples.first())
            assertEquals(spring.getValueFromNanos(100_000_000L), samples[hz / 10], .001f)
            assertEquals(stops.preview, samples.last(), .001f)
            assertTrue(samples.max() < stops.preview + 1)
        }
    }

    @Test fun retakingSpringStartsAtDisplayedTravelAndCancelsOldTarget() {
        val clock = BroadcastFrameClock()
        runBlocking(clock) {
            var level = 0
            val drawer = DrawerMotion(this, 2f, {}, { level = it }, stops, 0)
            drawer.move(-120f)
            drawer.release(-3200f)
            assertEquals(2, level)
            suspend fun frame(ms: Long) {
                yield()
                clock.sendFrame(ms * 1_000_000L)
                yield()
            }
            frame(1)
            frame(81)
            val displayed = drawer.travel
            assertTrue(displayed in 61f..721f)
            drawer.interrupt()
            frame(101)
            assertEquals(displayed, drawer.travel, .001f)
            drawer.move(60f)
            assertEquals(displayed - 30f, drawer.travel, .001f)
            drawer.release(3400f)
            assertEquals(0, level)
            frame(120)
            frame(1120)
            assertFalse(drawer.settling)
            assertEquals(0f, drawer.travel, .001f)
        }
    }
}
