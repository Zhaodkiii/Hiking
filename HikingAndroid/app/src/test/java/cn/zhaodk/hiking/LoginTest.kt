package cn.zhaodk.hiking

import org.junit.Assert.*
import org.junit.Test

class LoginTest {
    @Test
    fun pasteWithPlusOrInternationalAccessCode() {
        val expected = "+86" to "13800000000"
        assertEquals(expected, splitInternational("+86 138 0000 0000"))
        assertEquals(expected, splitInternational("008613800000000"))
        assertEquals(expected, splitInternational("8613800000000"))
    }

    @Test
    fun localDigitsRemainLocal() {
        assertNull(splitInternational("13800000000"))
        assertNull(splitInternational("+8613"))
        assertNull(splitInternational("1234567"))
    }

    @Test
    fun dialPlanMatchesIos() {
        assertEquals(32, phoneRegions.map { it.first }.distinct().size)
        assertEquals("+852" to "51234567", splitInternational("+852-51234567"))
    }
}
