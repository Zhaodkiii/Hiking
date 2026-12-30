package cn.zhaodk.hiking.explore

import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class VisibilityTest {
    @Test
    fun checkVisibilityOnlyAgainstCompleteValidResponse() {
        val batch = List(3) { UUID.randomUUID().toString() }
        val response = JSONObject().put("visible_version_ids", JSONArray(batch.take(1)))
        assertEquals(batch.drop(1).toSet(), deniedVersions(batch, response))
        assertTrue(runCatching { deniedVersions(batch, JSONObject()) }.isFailure)
        response.put("visible_version_ids", JSONArray().put(UUID.randomUUID().toString()))
        assertTrue(runCatching { deniedVersions(batch, response) }.isFailure)
        response.put("visible_version_ids", JSONArray(batch))
        assertTrue(deniedVersions(batch, response).isEmpty())
    }
}
