package cn.zhaodk.hiking.push

import java.util.UUID
import org.junit.Assert.*
import org.junit.Test

class DeliveryTest {
    private val envelope =
        mapOf(
            "binding_rev" to "17",
            "event_ref" to UUID.randomUUID().toString(),
            "expires_at" to "1040",
        )

    @Test
    fun currentBinding() {
        assertTrue(acceptsPush(envelope, "17", 1000))
        assertFalse(acceptsPush(envelope, "18", 1000))
        assertFalse(acceptsPush(envelope, null, 1000))
    }

    @Test
    fun rejectsExpiredAndMalformed() {
        assertFalse(acceptsPush(envelope, "17", 1040))
        assertFalse(acceptsPush(envelope + ("event_ref" to "wrong"), "17", 1000))
        assertFalse(acceptsPush(envelope - "expires_at", "17", 1000))
    }
}
