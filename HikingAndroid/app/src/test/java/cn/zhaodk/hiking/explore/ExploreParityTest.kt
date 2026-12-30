package cn.zhaodk.hiking.explore

import java.time.Instant
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class ExploreParityTest {
    @Test
    fun weatherKeepsDailyOnlyAndIgnoresIncompleteHours() {
        val first = JSONObject("""{"date":"2026-02-01","low":-2,"high":5,"code":1}""")
        val old = JSONObject().put("items", JSONArray().put(first))
        assertTrue(parseWeather(old).single().hours.isEmpty())
        val second =
            JSONObject(first.toString())
                .put("date", "2026-02-02")
                .put(
                    "current",
                    JSONObject("""{"time":"13:45","temperature":3,"code":1,"wind_ms":2.3}"""),
                )
                .put(
                    "hours",
                    JSONArray(
                        """[
                {"time":"02:00","temperature":1,"code":1,"wind_ms":4.6,"rain_percent":77},
                {"time":"02:00","temperature":2,"code":0,"wind_ms":-1,"rain_percent":105},
                {"time":"25:00","temperature":0,"code":3},
                {"time":"03:00","temperature":null,"code":2}
            ]"""
                    ),
                )
        val days =
            parseWeather(JSONObject().put("items", JSONArray().put(second).put(first).put(second)))
        assertEquals(2, days.size)
        assertEquals(-2, days.first().low)
        assertEquals("13:45", days.last().current?.time)
        assertEquals(2, days.last().hours.size)
        assertEquals(77, days.last().hours.first().rain)
        assertNull(days.last().hours.last().rain)
        assertNull(days.last().hours.last().wind)
    }

    @Test
    fun liveMapRejectsExpiredDuplicateAndInvalidSamples() {
        val now = Instant.parse("2026-12-25T04:15:31Z")
        fun visitor(id: String, ttl: Long, lat: Double = 30.0) =
            JSONObject()
                .put("session_id", id)
                .put("expires_at", now.plusSeconds(ttl).toString())
                .put("center", JSONObject().put("lat", lat).put("lon", 119.8))
        val rows =
            listOf(
                visitor("a", 1),
                visitor("b", 0),
                visitor("c", -1),
                visitor("a", 1),
                visitor("f", 1, 93.1),
                visitor("", 15),
                visitor("d", 1).put("expires_at", ""),
            )
        assertEquals("a", activeVisitors(rows, now).single().text("session_id"))
        assertTrue(activeVisitors(rows, now.plusSeconds(1)).isEmpty())
    }

    @Test
    fun routeMarkerMergesOnlyEndpointsWithinEightMetres() {
        assertTrue(isClosedTrail(31.0 to 118.0, 31.00007 to 118.0))
        assertFalse(isClosedTrail(31.0 to 118.0, 31.00008 to 118.0))
        assertTrue(isClosedTrail(0.0 to 179.99999, 0.0 to -179.99999))
    }

    @Test
    fun durationDoesNotInventTimesOrDropMinutes() {
        assertEquals("—", durationLabel(0, true))
        assertEquals("2 小时", durationLabel(7200, true))
        assertEquals("1 小时 40 分钟", durationLabel(6000, true))
        assertEquals("20 min", durationLabel(1200, false))
    }
}
