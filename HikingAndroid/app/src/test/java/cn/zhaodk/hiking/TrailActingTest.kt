package cn.zhaodk.hiking

import kotlin.math.*
import org.junit.Assert.*
import org.junit.Test

class TrailActingTest {
    @Test
    fun allStylesAndEquipmentHaveSeamlessLoops() {
        val periods = listOf(8.6, 8.2, 9.0, 7.1, 7.8, 6.6, 10.2)
        periods.forEachIndexed { style, seconds ->
            repeat(4) { gear ->
                val rig = TrailActing(style, gear)
                assertEquals(seconds, rig.duration, 1e-7)
                val before = rig.frame(.000001)
                val after = rig.frame(seconds - .000001)
                assertArrayEquals(before.neck.matrix(), after.neck.matrix(), .0001f)
                assertArrayEquals(before.arm.matrix(), after.arm.matrix(), .0001f)
                assertTrue((before.shift - after.shift).length < .0001f)
                repeat(121) { i ->
                    val pose = rig.frame(i * seconds / 120)
                    assertTrue(pose.weight.z in 0f..1f)
                    assertTrue(pose.affect.x in 0f..1.001f)
                    assertTrue(pose.lids.x in 0f..1f)
                    assertTrue(pose.lids.y in 0f..1f)
                    assertTrue(pose.poleScale in .65f..1.35f)
                    val axis = pose.neck.rotated(ActorVector(0f, 0f, 1f))
                    assertEquals(1f, axis.length, .0001f)
                }
            }
        }
    }

    @Test
    fun waveAndCameraReadTheSameClock() {
        val camera = TrailActing(1, 1)
        val shot = camera.frame(camera.duration * 2.6 / 8)
        assertEquals(1f, shot.lids.y, .001f)
        assertEquals(0f, shot.lids.x, .001f)
        assertTrue(shot.lift.y > .4f)
        val map = TrailActing(1, 3)
        val reading = map.frame(map.duration * 2.64 / 8)
        assertTrue(reading.lift.y in 0.11f..0.14f)
        assertTrue(reading.neck.rotated(ActorVector(0f, 0f, 1f)).y < -0.3f)
        val guide = TrailActing(0, 2)
        assertEquals(1f, guide.frame(guide.duration * 1.92 / 8.0).lids.x, .0001f)
    }

    @Test
    fun poseDetailsPreserveShiftAndRelativeTiming() {
        val guide = TrailActing(0, 2)
        val first = guide.frame(0.0)
        assertEquals(.126f * .24f, first.shift.x, .00001f)
        assertEquals(-.106f * .12f, first.shift.y, .00001f)
        assertEquals(.38f, first.affect.x, .00001f)
        val staggered = TrailActing(0, 2, -3)
        assertEquals(guide.duration + .201, staggered.duration, 1e-8)
        assertArrayEquals(
            first.neck.matrix(),
            staggered.frame(staggered.duration * (1.0 - 4.0 / 17)).neck.matrix(),
            .0001f,
        )
    }
}
