package cn.zhaodk.hiking.social

import org.junit.Assert.*
import org.junit.Test

class RecentChatsTest {
    @Test
    fun onlyTextSurvives() {
        val sample =
            obj(
                "id" to "1",
                "body" to "你好",
                "location" to obj("lat" to 22.0),
                "author" to obj("name" to "徒友", "avatar_url" to "private"),
                "attachments" to listOf("secret"),
            )
        val result =
            recentText(
                listOf(sample, obj("id" to "2", "body" to "位置", "pin" to obj("lat" to 13.0))),
                false,
            )
        assertEquals(1, result.length())
        val row = result.getJSONObject(0)
        assertEquals("你好", row.getString("body"))
        assertFalse(row.has("location"))
        assertFalse(row.has("attachments"))
        assertFalse(row.getJSONObject("author").has("avatar_url"))
    }
}
