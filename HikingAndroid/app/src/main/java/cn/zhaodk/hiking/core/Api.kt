package cn.zhaodk.hiking.core

import android.content.Context
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import cn.zhaodk.hiking.BuildConfig
import java.io.IOException
import java.security.KeyStore
import java.security.SecureRandom
import java.util.*
import java.util.concurrent.TimeUnit
import javax.crypto.*
import javax.crypto.spec.GCMParameterSpec
import kotlin.coroutines.AbstractCoroutineContextElement
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import okhttp3.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.*

fun tr(zh: String, en: String) = if (Locale.getDefault().language == "zh") zh else en

class ApiError(val status: Int, val code: String, message: String, val details: JSONObject) :
    IOException(message)

internal fun decodeResponse(status: Int, text: String): JSONObject {
    val raw =
        if (text.isBlank()) JSONObject()
        else runCatching { JSONTokener(text).nextValue() }.getOrNull()
    val obj = raw as? JSONObject
    if (status !in 200..299 || (obj?.optInt("code", 0) ?: 0) != 0) {
        val error = obj?.optJSONObject("error") ?: obj?.optJSONObject("data") ?: JSONObject()
        val msg = error.optString("message").ifBlank { obj?.optString("msg").orEmpty() }
        throw ApiError(
            status,
            error.optString("code", msg),
            msg.ifBlank { "服务暂时不可用 ($status)" },
            error,
        )
    }
    return when (val d = if (obj?.has("data") == true) obj.opt("data") else raw) {
        is JSONArray -> JSONObject().put("items", d)
        is JSONObject -> d
        JSONObject.NULL -> JSONObject()
        else -> throw IOException("服务返回格式异常")
    }
}

private class Vault(context: Context) {
    private val prefs =
        context.getSharedPreferences("session-" + BuildConfig.API_ROOT.hashCode(), 0)
    private val key by lazy {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        store.getKey("OnTrail.Session", null) as? SecretKey
            ?: KeyGenerator.getInstance("AES", "AndroidKeyStore").run {
                init(
                    KeyGenParameterSpec.Builder(
                            "OnTrail.Session",
                            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                        )
                        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                        .build()
                )
                generateKey()
            }
    }

    fun read(): JSONObject {
        val value = prefs.getString("vault", null) ?: return JSONObject()
        return decrypt(Base64.getDecoder().decode(value))
    }

    fun decrypt(bytes: ByteArray, scope: String? = null): JSONObject {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, bytes.copyOfRange(0, 12)))
        if (scope != null) cipher.updateAAD(scope.toByteArray())
        return JSONObject(String(cipher.doFinal(bytes, 12, bytes.size - 12), Charsets.UTF_8))
    }

    fun encrypt(value: JSONObject, scope: String? = null): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key)
        if (scope != null) cipher.updateAAD(scope.toByteArray())
        return cipher.iv + cipher.doFinal(value.toString().toByteArray())
    }

    fun write(value: JSONObject) {
        val encoded = Base64.getEncoder().encodeToString(encrypt(value))
        check(prefs.edit().putString("vault", encoded).commit()) { "无法保存本机凭据" }
    }
}

class AccountScope(val owner: String) : AbstractCoroutineContextElement(Key) {
    companion object Key : CoroutineContext.Key<AccountScope>
}

object Api {
    val baseUrl = BuildConfig.API_ROOT
    private val http =
        OkHttpClient.Builder()
            .connectTimeout(8, TimeUnit.SECONDS)
            .readTimeout(24, TimeUnit.SECONDS)
            .followRedirects(false)
            .followSslRedirects(false)
            .build()
    private lateinit var vault: Vault
    private lateinit var install: JSONObject
    private val lock = Mutex()
    val session = MutableStateFlow<JSONObject?>(null)
    val userId
        get() = session.value?.optString("user_id")?.takeIf { it.isNotBlank() }

    val token
        get() = session.value?.optString("access_token")?.takeIf { it.isNotBlank() }

    val guest
        get() = session.value?.optBoolean("is_device_account") == true

    val deviceId
        get() = install.getString("device_id")

    internal fun encodeCache(value: JSONObject, key: String) = vault.encrypt(value, "chat." + key)

    internal fun decodeCache(value: ByteArray, key: String) = vault.decrypt(value, "chat." + key)

    fun init(context: Context) {
        vault = Vault(context)
        install = runCatching { vault.read() }.getOrElse { JSONObject() }
        if (!install.has("device_id")) {
            val secret = ByteArray(32).apply { SecureRandom().nextBytes(this) }
            install
                .put("device_id", UUID.randomUUID().toString())
                .put("device_secret", Base64.getEncoder().encodeToString(secret))
            vault.write(install)
        }
        session.value = install.optJSONObject("session")
    }

    fun identity(secret: Boolean = false) =
        JSONObject().put("bundle_id", BuildConfig.ACCOUNT_BUNDLE).put("device_id", deviceId).apply {
            if (secret && guest) put("device_secret", install.getString("device_secret"))
        }

    private fun save(value: JSONObject?) {
        val next = JSONObject(install.toString()).put("session", value ?: JSONObject.NULL)
        vault.write(next)
        install = next
        session.value = value
    }

    suspend fun login(path: String, body: JSONObject) =
        withContext(Dispatchers.IO) {
            // Only device login can register the local secret. First-time OTP login has no guest to
            // link.
            if (path == "auth/device/login/")
                body.put("device_secret", install.getString("device_secret"))
            val data = wire("POST", path, body, null, null)
            check(data.has("user_id") && data.has("access_token") && data.has("refresh_token")) {
                "登录信息不完整"
            }
            data.put("android_login_at", System.currentTimeMillis())
            data.put(
                "android_login_method",
                when (path) {
                    "otp/phone/verify/" -> "手机号验证码"
                    "otp/email/verify/" -> "邮箱验证码"
                    "auth/google/login/" -> "Google"
                    else -> "游客"
                },
            )
            lock.withLock { save(data) }
            runCatching {
                post(
                    "device/register/",
                    identity()
                        .put("platform", "android")
                        .put("system_version", Build.VERSION.RELEASE)
                        .put("device_model", Build.MODEL)
                        .put("device_model_name", Build.MANUFACTURER + " " + Build.MODEL)
                        .put("app_version", BuildConfig.VERSION_NAME)
                        .put("time_zone", TimeZone.getDefault().id)
                        .put("language_code", Locale.getDefault().language)
                        .put("region_code", Locale.getDefault().country),
                )
            }
            Unit
        }

    suspend fun logout() =
        withContext(Dispatchers.IO) {
            val previous = lock.withLock { token.also { save(null) } }
            if (previous != null)
                withContext(NonCancellable) {
                    wire(
                        "POST",
                        "auth/logout/",
                        JSONObject(),
                        UUID.randomUUID().toString(),
                        previous,
                    )
                }
        }

    suspend fun get(path: String) = request("GET", path, null, null)

    suspend fun post(path: String, body: JSONObject = JSONObject(), key: String? = null) =
        request("POST", path, body, key)

    suspend fun patch(
        path: String,
        body: JSONObject,
        key: String? = null,
        ifMatch: String? = null,
    ) = request("PATCH", path, body, key, ifMatch)

    suspend fun put(path: String, body: JSONObject = JSONObject(), key: String? = null) =
        request("PUT", path, body, key)

    suspend fun delete(
        path: String,
        body: JSONObject? = null,
        key: String? = null,
        ifMatch: String? = null,
    ) = request("DELETE", path, body, key, ifMatch)

    private suspend fun request(
        method: String,
        path: String,
        body: JSONObject?,
        key: String?,
        ifMatch: String? = null,
    ) =
        withContext(Dispatchers.IO) {
            val before = session.value
            val id = before?.optString("user_id")
            val current = before?.optString("access_token")
            coroutineContext[AccountScope]?.let { require(it.owner == id) { "当前账号已更改" } }
            val operation = if (method == "GET") null else key ?: UUID.randomUUID().toString()
            val result =
                try {
                    wire(method, path, body, operation, current, ifMatch)
                } catch (e: ApiError) {
                    if (e.status != 401 || current == null) throw e
                    val retry =
                        lock.withLock {
                            if (id != userId) throw e
                            if (current == token) {
                                val pair =
                                    try {
                                        wire(
                                            "POST",
                                            "auth/token/refresh/",
                                            identity()
                                                .put(
                                                    "refresh_token",
                                                    before.getString("refresh_token"),
                                                ),
                                            null,
                                            null,
                                        )
                                    } catch (expired: ApiError) {
                                        if (expired.status == 401) save(null)
                                        throw expired
                                    }
                                check(pair.optString("user_id", id.orEmpty()) == id)
                                val updated =
                                    JSONObject(before.toString())
                                        .put("access_token", pair.getString("access_token"))
                                if (!pair.isNull("refresh_token"))
                                    updated.put("refresh_token", pair.getString("refresh_token"))
                                save(updated)
                            }
                            token ?: throw e
                        }
                    wire(method, path, body, operation, retry, ifMatch)
                }
            if (id != userId) throw CancellationException("账号已切换")
            result
        }

    private fun wire(
        method: String,
        path: String,
        body: JSONObject?,
        operation: String?,
        bearer: String?,
        ifMatch: String? = null,
    ): JSONObject {
        val admin = path.startsWith("admin/")
        val root = if (admin) baseUrl.removeSuffix("v1/") + "admin/v1/" else baseUrl
        val endpoint =
            root +
                if (admin) path.removePrefix("admin/")
                else path.removePrefix("/").removePrefix("api/v1/")
        val request =
            Request.Builder()
                .url(endpoint)
                .header("X-Request-ID", UUID.randomUUID().toString())
                .header("Accept", "application/json")
                .header("Accept-Language", Locale.getDefault().toLanguageTag())
                .apply {
                    if (bearer != null) header("Authorization", "Bearer $bearer")
                    if (ifMatch != null) header("If-Match", ifMatch)
                    if (operation != null) header("Idempotency-Key", operation)
                }
                .method(method, body?.toString()?.toRequestBody("application/json".toMediaType()))
                .build()
        require(request.url.toString().startsWith(root))
        return http.newCall(request).execute().use {
            decodeResponse(it.code, it.body?.string().orEmpty())
        }
    }
}
