package cn.zhaodk.hiking

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import cn.zhaodk.hiking.core.*
import cn.zhaodk.hiking.recording.*
import java.io.File
import java.util.UUID
import kotlinx.coroutines.*
import org.junit.*
import org.junit.Assert.*
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class DeviceTest {
    private val context
        get() = InstrumentationRegistry.getInstrumentation().targetContext

    @Test
    fun segmentedTrackRoundTripAndPrivateStorage() {
        val owner = UUID.randomUUID().toString()
        val start = System.currentTimeMillis() - 150000
        val original =
            Hike(
                owner = owner,
                start = start,
                end = start + 90000,
                activeMs = 50000,
                points =
                    List(5) { i ->
                        TrackPoint(
                            i / 3,
                            Fix(27.1 + i * .001, 114.1, start + i * 15000, 4.0, 123.0, 2.0),
                            if (i < 3) "start" else "resume",
                        )
                    },
                marks = listOf(Mark(title = "岔口", lat = 27.1, lon = 114.1)),
            )
        val file = File.createTempFile("track", ".gz", context.cacheDir)
        val store = Store.get(context)
        try {
            TrackFiles.gzip(original, file)
            val decoded = TrackFiles.restore(file.inputStream(), original.id)
            assertEquals(original.points.map { it.fix }, decoded.map { it.fix })
            assertEquals(2, decoded.groupBy { it.segment }.size)
            store.save(original)
            assertEquals(original.points, store.load(original.id, owner)!!.points)
            assertEquals("岔口", store.load(original.id, owner)!!.marks.single().title)
            assertNull(store.load(original.id, "someone-else"))
            assertThrows(IllegalArgumentException::class.java) {
                store.save(original.copy(owner = "someone-else"))
            }
        } finally {
            file.delete()
            store.delete(original.id, owner)
        }
    }

    @Test
    fun localDjangoSessionAndSnapshot() {
        Assume.assumeTrue(
            BuildConfig.API_ROOT == "http://127.0.0.1:18290/api/v1/" && Api.userId == null
        )
        runBlocking {
            assertTrue(Api.get("hiking/routes/?explore=true").getJSONArray("items").length() > 0)
            Api.login("auth/device/login/", Api.identity(true))
            try {
                val id = requireNotNull(Api.userId)
                assertTrue(Api.guest)
                assertEquals(id, Api.get("auth/session/").optString("user_id"))
                val h =
                    Hike(
                        owner = id,
                        start = 1725000000000,
                        end = 1725000060000,
                        activeMs = 40000,
                        marks = listOf(Mark(title = "岔口", lat = 27.0, lon = 114.0)),
                    )
                val payload = snapshot(h, null, emptyMap())
                val path = "hiking/activities/${h.id}/"
                val target =
                    path +
                        "snapshots/" +
                        payload.getJSONObject("revision").getString("snapshot_id") +
                        "/"
                val response = Api.put(target, payload)
                assertEquals(1, response.getInt("server_revision"))
                assertEquals(
                    response.getString("snapshot_id"),
                    Api.put(target, payload).getString("snapshot_id"),
                )
                assertEquals(
                    "岔口",
                    Api.get(path).getJSONArray("waypoints").getJSONObject(0).getString("name"),
                )
            } finally {
                Api.logout()
            }
            assertNull(Api.token)
        }
    }

    @Test
    fun cameraFileImportRotationAndNonDestructiveEdit() {
        val photo = File.createTempFile("image", ".jpg", context.cacheDir)
        try {
            val input =
                android.graphics.Bitmap.createBitmap(
                    3400,
                    800,
                    android.graphics.Bitmap.Config.ARGB_8888,
                )
            try {
                input.eraseColor(android.graphics.Color.BLUE)
                photo.outputStream().use {
                    assertTrue(input.compress(android.graphics.Bitmap.CompressFormat.JPEG, 95, it))
                }
            } finally {
                input.recycle()
            }
            androidx.exifinterface.media.ExifInterface(photo).apply {
                setLatLong(27.47, 114.13)
                saveAttributes()
            }
            val work = PhotoWork(context.importPhoto(android.net.Uri.fromFile(photo)))
            try {
                assertNull(androidx.exifinterface.media.ExifInterface(work.rendered).latLong)
                val edit = PhotoEdit(EditKind.Rotate)
                val edited = PhotoWork(work.flatten(listOf(edit)))
                try {
                    assertEquals(EditKind.Rotate, edited.read().single().kind)
                    val preview = edited.render(edited.read(), true)
                    assertEquals(200, preview.width)
                    assertEquals(850, preview.height)
                    preview.recycle()
                    val original = edited.render(emptyList(), false)
                    assertEquals(1700, original.width)
                    assertEquals(400, original.height)
                    original.recycle()
                } finally {
                    edited.delete()
                }
            } finally {
                work.delete()
            }
        } finally {
            photo.delete()
        }
    }

    @Test
    fun localFixtureChatAcrossTwoAccounts() {
        Assume.assumeTrue(
            BuildConfig.API_ROOT == "http://127.0.0.1:18290/api/v1/" &&
                Api.userId == null &&
                InstrumentationRegistry.getArguments().getString("fixtures") == "true"
        )
        runBlocking {
            suspend fun login(index: Int) {
                val phone = "+861380000000$index"
                val fields = Api.identity().put("phone_number", phone)
                val challenge = Api.post("otp/phone/request/", fields.put("scene", "login"))
                Api.login(
                    "otp/phone/verify/",
                    Api.identity(true)
                        .put("phone_number", phone)
                        .put("otp_id", challenge.getString("otp_id"))
                        .put("code", "135790"),
                )
                assertFalse(Api.guest)
                assertTrue(Api.get("hiking/me/profile/").has("profile"))
            }
            try {
                login(0)
                val sender = Api.userId
                var room = ""
                cn.zhaodk.hiking.social.publicPlaces { batch ->
                    batch
                        .firstOrNull { it.optString("room_state") == "open" }
                        ?.let { room = it.getString("room_id") }
                }
                assertTrue(room.isNotEmpty())
                val base = "hiking/map-chat/rooms/$room/"
                val uuid = UUID.randomUUID().toString()
                val msg =
                    org.json
                        .JSONObject()
                        .put("client_message_id", uuid)
                        .put("kind", "text")
                        .put("body", "本地回归测试")
                        .put("presence_snapshot", org.json.JSONObject().put("identity", "unknown"))
                        .put("location", org.json.JSONObject().put("state", "omitted"))
                val path = base + "messages/"
                val revision = Api.get(base).getInt("visibility_revision")
                val subscribed = CompletableDeferred<Unit>()
                val event = CompletableDeferred<Unit>()
                val live = launch {
                    cn.zhaodk.hiking.social.observe(room, revision) { frame ->
                        when (frame.getString("type")) {
                            "subscribed" -> subscribed.complete(Unit)
                            "room.event" -> event.complete(Unit)
                        }
                    }
                }
                val mid =
                    try {
                        withTimeout(12000) { subscribed.await() }
                        val sent = Api.post(path, msg, uuid).getString("message_id")
                        withTimeout(12000) { event.await() }
                        sent
                    } finally {
                        live.cancelAndJoin()
                    }
                assertEquals(mid, Api.post(path, msg, uuid).getString("message_id"))
                Api.logout()
                login(1)
                assertNotEquals(sender, Api.userId)
                val list = Api.get(path + "?limit=30").getJSONArray("items")
                val history = cn.zhaodk.hiking.social.RecentChats(context, Api.userId, room)
                history.write(List(list.length()) { list.getJSONObject(it) })
                assertTrue(history.read()!!.any { it.getString("id") == mid })
                assertNull(cn.zhaodk.hiking.social.RecentChats(context, sender, room).read())
                history.clear()
                assertNull(history.read())
                assertEquals(
                    1,
                    (0 until list.length()).count { list.getJSONObject(it).optString("id") == mid },
                )
                assertTrue(Api.post("hiking/map-chat/realtime-tickets/").has("ticket"))
                assertTrue(Api.get("hiking/map-chat/inbox/?folder=main&limit=50").has("items"))
            } finally {
                if (Api.userId != null) Api.logout()
            }
        }
    }
}
