package cn.zhaodk.hiking.push

import android.app.*
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.core.app.NotificationCompat
import cn.zhaodk.hiking.*
import cn.zhaodk.hiking.core.*
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import java.time.Instant
import java.util.UUID
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject

internal fun acceptsPush(data: Map<String, String>, binding: String?, now: Long): Boolean {
    val event = data["event_ref"] ?: return false
    val expires = data["expires_at"]?.toLongOrNull() ?: return false
    return !binding.isNullOrBlank() &&
        binding == data["binding_rev"] &&
        expires > now &&
        runCatching { UUID.fromString(event).toString() == event }.getOrDefault(false)
}

internal object MobilePush {
    val configured = BuildConfig.FIREBASE_APP_ID.isNotEmpty()
    private lateinit var app: Application
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val mutex = Mutex()
    private val status = MutableStateFlow("")
    val message = status.asStateFlow()
    private const val endpoint = "notifications/endpoints/current/"
    private val prefs
        get() = app.getSharedPreferences("delivery-" + Api.baseUrl.hashCode(), Context.MODE_PRIVATE)

    private val manager
        get() = app.getSystemService(NotificationManager::class.java)

    val binding
        get() =
            if (
                !Api.guest && Api.userId != null && Api.userId == prefs.getString("boundUser", null)
            )
                prefs.getString("binding", null)
            else null

    fun start(application: Application) {
        app = application
        if (!configured) return
        if (FirebaseApp.getApps(app).isEmpty()) {
            FirebaseApp.initializeApp(
                app,
                FirebaseOptions.Builder()
                    .setApplicationId(BuildConfig.FIREBASE_APP_ID)
                    .setProjectId(BuildConfig.FIREBASE_PROJECT)
                    .setApiKey(BuildConfig.FIREBASE_API_KEY)
                    .setGcmSenderId(BuildConfig.FIREBASE_SENDER)
                    .build(),
            )
        }
        scope.launch {
            Api.session
                .map { it?.optString("user_id") }
                .distinctUntilChanged()
                .collect { owner ->
                    if (owner != prefs.getString("boundUser", null)) {
                        clear()
                        manager.activeNotifications
                            .filter { it.tag?.startsWith("trail.notice.") == true }
                            .forEach { manager.cancel(it.tag, it.id) }
                    }
                    refresh()
                }
        }
    }

    private fun clear() {
        prefs.edit().remove("boundUser").remove("binding").remove("renew").apply()
        status.value = ""
    }

    private suspend fun token(): String = suspendCancellableCoroutine { continuation ->
        FirebaseMessaging.getInstance().token.addOnCompleteListener {
            if (continuation.isActive) {
                if (it.isSuccessful) continuation.resume(it.result)
                else continuation.resumeWithException(it.exception ?: IllegalStateException())
            }
        }
    }

    fun refresh(explicit: Boolean = false, changed: Boolean = false) {
        if (!configured) return
        val owner = Api.userId?.takeUnless { Api.guest } ?: return
        scope.launch(AccountScope(owner)) {
            mutex.withLock {
                if (owner != Api.userId) return@withLock
                try {
                    if (!manager.areNotificationsEnabled()) {
                        if (binding != null) {
                            Api.delete(endpoint, JSONObject(), ifMatch = "\"$binding\"")
                            clear()
                        }
                        return@withLock
                    }
                    val now = System.currentTimeMillis()
                    if (!explicit && !changed && binding != null && prefs.getLong("renew", 0) > now)
                        return@withLock
                    if (!explicit && !prefs.getBoolean("optin.$owner", false)) return@withLock
                    status.value = tr("正在登记设备", "Registering device")
                    val raw = token()
                    val rev = maxOf(now, prefs.getLong("rev", 0) + 1)
                    prefs.edit().putLong("rev", rev).apply()
                    val caps =
                        JSONObject()
                            .put("alert", "enabled")
                            .put("sound", "enabled")
                            .put("badge", "unsupported")
                            .put("notification_center", "enabled")
                            .put("lock_screen", "enabled")
                    val body =
                        JSONObject()
                            .put("installation_id", Api.deviceId)
                            .put("transport", "fcm")
                            .put("environment", BuildConfig.PUSH_ENVIRONMENT)
                            .put("topic", BuildConfig.ACCOUNT_BUNDLE)
                            .put("registration_rev", rev.toString())
                            .put("permission", "authorized")
                            .put("capabilities", caps)
                            .put("client_build", BuildConfig.VERSION_CODE.toString())
                            .put("explicit_enable", explicit)
                            .put(
                                "token_hex",
                                raw.toByteArray().joinToString("") { "%02x".format(it) },
                            )
                    val data = Api.put(endpoint, body)
                    if (owner != Api.userId) return@withLock
                    val expires = Instant.parse(data.getString("lease_until")).toEpochMilli()
                    prefs
                        .edit()
                        .putString("boundUser", owner)
                        .putString("binding", data.getString("binding_rev"))
                        .putBoolean("optin.$owner", true)
                        .putLong("renew", minOf(now + 86400000, expires - 3600000))
                        .apply()
                    status.value = tr("已开启此设备推送", "Notifications enabled on this device")
                } catch (e: CancellationException) {
                    throw e
                } catch (_: Exception) {
                    status.value =
                        tr(
                            "设备登记失败，请检查网络及 Google Play 服务",
                            "Check your connection and Google Play services",
                        )
                }
            }
        }
    }
}

@Composable
fun DeliveryStatus() {
    val status by MobilePush.message.collectAsState()
    val ink = MaterialTheme.colorScheme.onSurfaceVariant
    Column(Modifier.padding(horizontal = 16.dp, vertical = 4.dp)) {
        if (!MobilePush.configured)
            Text(
                tr(
                    "当前版本仅支持应用内消息和徒步记录通知。",
                    "This build supports in-app messages and recording notifications.",
                ),
                color = ink,
            )
        else if (Api.userId != null && !Api.guest) {
            if (status.isNotBlank()) Text(status, color = ink)
            val context = androidx.compose.ui.platform.LocalContext.current
            TextButton(
                { MobilePush.refresh(explicit = true) },
                enabled =
                    context
                        .getSystemService(NotificationManager::class.java)
                        .areNotificationsEnabled(),
            ) {
                Text(
                    if (MobilePush.binding == null) tr("开启此设备推送", "Enable on this device")
                    else tr("重新登记设备", "Register again")
                )
            }
        }
    }
}

class TrailPushService : FirebaseMessagingService() {
    override fun onNewToken(token: String) {
        MobilePush.refresh(changed = true)
    }

    override fun onMessageReceived(message: RemoteMessage) {
        val data = message.data
        if (
            !MobilePush.configured ||
                !acceptsPush(data, MobilePush.binding, Instant.now().epochSecond)
        )
            return
        val event = data.getValue("event_ref")
        val manager = getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return
        val silent = data["sound"] != "1"
        val channel = if (silent) "notice.quiet" else "notice.normal"
        val category =
            NotificationChannel(
                channel,
                if (silent) tr("静默消息", "Quiet messages") else tr("消息", "Messages"),
                if (silent) NotificationManager.IMPORTANCE_LOW
                else NotificationManager.IMPORTANCE_DEFAULT,
            )
        if (silent) category.setSound(null, null)
        manager.createNotificationChannel(category)
        val open =
            PendingIntent.getActivity(
                this,
                event.hashCode(),
                Intent(this, MainActivity::class.java)
                    .setAction("cn.zhaodk.hiking.NOTICES")
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        val notification =
            NotificationCompat.Builder(this, channel)
                .setSmallIcon(cn.zhaodk.hiking.R.drawable.ic_trail_message)
                .setContentTitle(data["title"]?.take(100))
                .setContentText(data["body"]?.take(250))
                .setContentIntent(open)
                .setAutoCancel(true)
                .setOnlyAlertOnce(true)
                .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                .build()
        if (
            Build.VERSION.SDK_INT >= 33 &&
                checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) !=
                    android.content.pm.PackageManager.PERMISSION_GRANTED
        )
            return
        manager.notify("trail.notice.$event", 1, notification)
    }
}
