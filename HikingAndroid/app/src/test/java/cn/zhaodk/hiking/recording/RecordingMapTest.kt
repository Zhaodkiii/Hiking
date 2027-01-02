package cn.zhaodk.hiking.recording

import cn.zhaodk.hiking.core.MapRecordingEntry
import java.util.UUID
import kotlinx.coroutines.*
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class RecordingMapTest {
    private val owner = "35"
    private val plan = UUID.randomUUID().toString()
    private val room = UUID.randomUUID().toString()
    private val entry = MapRecordingEntry(owner, room, "环线", comments = false)
    private val hike = Hike(owner = owner)

    @Test
    fun explicitRoomWinsOnlyAfterStartAndNeverCarriesSharing() {
        val live = RecordLive()
        live.bind(entry, hike.copy(pauseReason = "paused"))
        live.bind(entry, hike.copy(owner = "99"))
        live.bind(entry, hike.copy(end = 4000L))
        assertNull(live.current)
        live.bind(entry, hike)
        assertEquals(room, live.current?.id)
        assertFalse(live.comments)
        live.resolveTeams(listOf(RecordRoom("another", "队伍", plan)), plan)
        assertEquals(room, live.current?.id)
        assertEquals(0, live.sharing)
        assertFalse(live.avatar)
        live.select(null)
        live.bind(entry, hike)
        assertNull(live.current)
        assertTrue(live.disabled)
    }

    @Test
    fun planEntryRequiresCurrentMembershipAndMatchesExactly() {
        val active = hike.copy(planId = plan)
        val request = entry.copy(planId = plan)
        val live = RecordLive()
        live.bind(request, hike)
        assertNull(live.pendingPlan)
        live.bind(request, active)
        assertNull(live.current)
        assertFalse(live.canDiscover)
        val team = RecordRoom("canonical", "我的队伍", plan)
        val other = RecordRoom("unrelated", "另一队", UUID.randomUUID().toString())
        live.resolveTeams(listOf(other, team), plan)
        assertEquals(team, live.current)
        assertFalse(live.comments)
        live.resolveTeams(listOf(other), plan)
        assertNull(live.current)
        live.resolveTeams(listOf(other, team), plan)
        assertNull(live.current)
    }

    @Test
    fun hiddenActiveTeamIsAvailableOnlyToMember() {
        val row = JSONObject().put("room_id", room).put("plan_id", plan).put("title", "环线")
            .put("lifecycle", "active").put("map_visible", false).put("map_enabled", false)
        assertTrue(recordingTeams(listOf(row)).isEmpty())
        row.put("my_id", UUID.randomUUID().toString())
        assertEquals(plan, recordingTeams(listOf(row)).single().plan)
        row.put("lifecycle", "ended")
        assertTrue(recordingTeams(listOf(row)).isEmpty())
    }

    @Test
    fun commentPreferenceFollowsRoomAndChangingRoomsStopsSharing() {
        val live = RecordLive()
        live.bind(entry, hike)
        live.avatar = true
        live.sharing = 15
        live.select(RecordRoom("another", "队伍", plan))
        assertEquals(0, live.sharing)
        assertFalse(live.avatar)
        assertTrue(live.comments)
        live.select(RecordRoom(room, "地点"))
        assertFalse(live.comments)
        live.expanded = false
        live.setCommentsVisible(true)
        assertTrue(live.expanded)
    }

    @Test
    fun trackingCyclesAndUsesOnlyFreshReliableCourse() {
        val mode = RecordingTracking.North
        assertEquals(RecordingTracking.Heading, mode.next())
        assertEquals(RecordingTracking.Free, mode.next().next())
        assertEquals(mode, mode.next().next().next())
        val fix = Fix(32.0, 119.5, 1000, accuracy = 50.0, course = 73.0, speed = .5)
        assertEquals(73f, mode.bearing(null, fix, 31000))
        assertNull(mode.bearing(null, fix, 31001))
        assertNull(mode.bearing(null, fix.copy(speed = .49), 1000))
        assertNull(mode.bearing(null, fix.copy(accuracy = 50.1), 1000))
        assertNull(mode.bearing(null, fix.copy(course = 360.0), 1000))
        assertEquals(25f, mode.bearing(25f, fix, 1000))
        assertNull(RecordingTracking.Free.bearing(25f, fix, 1000))
    }

    @Test
    fun headingTransitionPreservesWalkingScaleAndConvergesTo200Meters() {
        assertEquals(15.0, headingZoom(15.0, 150.0), .001)
        assertEquals(15.0, headingZoom(15.0, 250.0), .001)
        assertEquals(16.0, headingZoom(15.0, 400.0), .001)
        assertEquals(14.0, headingZoom(15.0, 100.0), .001)
        assertEquals(15.0, headingZoom(15.0, Double.NaN), .001)
    }

    @Test
    fun arrowsFollowDirectionAndAvoidAntimeridianWrap() {
        val east = listOf(0.0 to 0.0, 0.0 to 0.007)
        val arrows = routeArrows(east)
        assertEquals(6, arrows.size)
        assertEquals(0.001, arrows.first().point.second, 1e-8)
        assertEquals(0.0, arrows.last().angle.toDouble(), 1e-8)
        assertEquals(180.0, kotlin.math.abs(routeArrows(east.reversed()).first().angle.toDouble()), 1e-8)
        assertTrue(routeArrows(listOf(0.0 to 179.0, 0.0 to -179.0)).isEmpty())
        assertTrue(routeArrows(listOf(0.0 to 0.0, 0.0 to 0.0)).isEmpty())
    }

    @Test
    fun closedTrackUsesOnePinButNeverMergesDisconnectedSegments() {
        val loop = listOf(0.0 to 0.0, .002 to 0.0, 0.0 to .0001)
        assertEquals("end", recordingEndpoints(listOf(loop)).single().id)
        assertEquals(2, recordingEndpoints(listOf(loop, loop)).size)
        assertTrue(recordingEndpoints(emptyList()).isEmpty())
    }

    @Test
    fun offCourseProjectionFollowsNearestSegmentAndClearsWithPoorFix() {
        val path = listOf(0.0 to 0.0, 0.0 to .006).asReference()
        val monitor = Deviation(path)
        for (i in 0..3) {
            val point = Fix(if (i == 0) 0.0 else .001, .003, 1000L + i * 4000L, 4.0)
            monitor.observe(point, point.time)
        }
        val target = requireNotNull(monitor.offCourseTarget)
        assertEquals(0.0, target.first, 1e-8)
        assertEquals(.003, target.second, 1e-8)
        monitor.observe(Fix(.001, .003, 17000, 60.0), 17000)
        assertNull(monitor.offCourseTarget)
    }

    @Test
    fun attendanceStartsOncePerTeamAndFinishesAfterLocalSaveInOrder() = runBlocking {
        val events = mutableListOf<Pair<String, String>>()
        val release = CompletableDeferred<Unit>()
        val attendance = RecordingAttendance(this) { account, selected, id, action ->
            assertEquals(owner, account)
            assertEquals(plan, selected)
            if (action == "resume_activity") release.await()
            events.add(action to id)
        }
        attendance.enter(hike, plan)
        attendance.enter(hike, plan)
        attendance.finish(hike.copy(pauseReason = "paused"))
        attendance.finish(hike.copy(end = 55000))
        attendance.finish(hike.copy(end = 55000))
        yield()
        assertTrue(events.isEmpty())
        release.complete(Unit)
        coroutineContext.job.children.toList().joinAll()
        assertEquals(listOf("resume_activity", "finish_activity"), events.map { it.first })
        assertEquals(events.first().second, events.last().second)
    }
}
