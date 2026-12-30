package cn.zhaodk.hiking

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts.PickVisualMedia
import androidx.compose.animation.core.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.*
import androidx.compose.ui.graphics.*
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.*
import cn.zhaodk.hiking.recording.importPhoto
import coil.compose.AsyncImage
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import kotlinx.coroutines.*
import okhttp3.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONObject

private const val avatarPath = "accounts/me/avatar/"
private val avatarClient by lazy {
    OkHttpClient.Builder().followRedirects(false).followSslRedirects(false).build()
}

private suspend fun uploadPortrait(bytes: ByteArray, revision: String) {
    val sha =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
    val md5 =
        java.util.Base64.getEncoder().encodeToString(MessageDigest.getInstance("MD5").digest(bytes))
    val fields =
        JSONObject()
            .put("expected_revision", revision)
            .put("width", 768)
            .put("height", 768)
            .put("mime", "image/jpeg")
            .put("sha256", sha)
            .put("md5_base64", md5)
            .put("byte_count", bytes.size)
    val receipt = Api.post(avatarPath + "uploads/", fields)
    val grant = receipt.getJSONObject("upload")
    require(grant.getString("method") == "PUT" && bytes.size <= grant.getInt("max_bytes"))
    val headers = grant.getJSONObject("headers")
    val request =
        Request.Builder()
            .url(grant.getString("url"))
            .apply { for (name in headers.keys()) header(name, headers.getString(name)) }
            .put(bytes.toRequestBody("image/jpeg".toMediaType()))
            .build()
    require(request.isHttps)
    val id = receipt.getString("upload_id")
    avatarClient.newCall(request).execute().use { check(it.isSuccessful) }
    val result = Api.post(avatarPath + "uploads/$id/complete/", JSONObject().put("uploaded", true))
    check(result.optString("state") !in listOf("expired", "rejected", "removed", "cancelled"))
}

private fun android.content.Context.cropPortrait(uri: Uri): Bitmap {
    val file = importPhoto(uri)
    try {
        val image = requireNotNull(BitmapFactory.decodeFile(file.path))
        val side = minOf(image.width, image.height)
        require(side >= 256)
        val square =
            Bitmap.createBitmap(
                image,
                (image.width - side) / 2,
                (image.height - side) / 2,
                side,
                side,
            )
        val scaled = Bitmap.createScaledBitmap(square, 768, 768, true)
        if (image !== square) image.recycle()
        if (scaled !== square) square.recycle()
        return scaled
    } finally {
        file.delete()
    }
}

@Composable
internal fun ProfileAvatar(look: Look, initialUrl: String?, onChanged: () -> Unit) {
    val ctx = LocalContext.current
    val scope = rememberCoroutineScope()
    val owner = Api.userId ?: return
    var info by remember(owner) { mutableStateOf<JSONObject?>(null) }
    var show by remember { mutableStateOf(false) }
    var photo by remember { mutableStateOf<Bitmap?>(null) }
    var failure by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var removing by remember { mutableStateOf(false) }
    var revision by remember { mutableStateOf("") }
    val current = info?.optJSONObject("current")
    val url = if (info == null) initialUrl else current?.optString("large_url")
    fun task(block: suspend () -> Unit) {
        if (busy) return
        busy = true
        failure = ""
        scope.launch(AccountScope(owner)) {
            try {
                block()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                failure =
                    when {
                        e is ApiError && e.status in listOf(409, 412) -> "头像已更新，请重新打开后再试。"
                        e is IllegalArgumentException -> "请选择宽高至少为 256 像素的图片。"
                        else -> "操作未完成，请检查网络后重试。"
                    }
            } finally {
                busy = false
            }
        }
    }
    val picker =
        rememberLauncherForActivityResult(PickVisualMedia()) { uri ->
            if (uri != null) task { photo = withContext(Dispatchers.IO) { ctx.cropPortrait(uri) } }
        }
    LaunchedEffect(owner) {
        try {
            info = Api.get(avatarPath)
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {}
    }
    Column(
        Modifier.clip(RoundedCornerShape(12.dp)).clickable(enabled = !busy) {
            show = true
            task {
                info = Api.get(avatarPath)
                revision = info!!.getString("revision")
            }
        },
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(5.dp),
    ) {
        Box(
            Modifier.size(80.dp).clip(CircleShape).background(Color(0xffa4dfcc)),
            contentAlignment = Alignment.TopCenter,
        ) {
            if (!url.isNullOrBlank() && url != "null")
                AsyncImage(url, "头像", Modifier.matchParentSize(), contentScale = ContentScale.Crop)
            else
                HikerModel(
                    look,
                    Modifier.wrapContentSize(Alignment.TopCenter, unbounded = true)
                        .requiredSize(131.dp, 202.dp),
                    0f,
                )
        }
        Text("设置头像", color = MaterialTheme.colorScheme.primary, fontSize = 15.sp)
    }
    if (show)
        AlertDialog(
            onDismissRequest = {
                if (!busy) {
                    show = false
                    photo = null
                    removing = false
                }
            },
            title = { Text(if (removing) "移除头像？" else if (photo != null) "确认使用此头像？" else "设置头像") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    photo?.let {
                        Image(
                            it.asImageBitmap(),
                            "头像预览",
                            Modifier.align(Alignment.CenterHorizontally)
                                .size(162.dp)
                                .clip(CircleShape),
                        )
                    }
                    if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
                    else if (failure.isNotEmpty())
                        Text(failure, color = MaterialTheme.colorScheme.error)
                    else if (removing) Text("移除后会显示你的徒步形象。")
                    else if (photo == null) {
                        if (info?.optBoolean("can_upload") == true)
                            TextButton({
                                picker.launch(PickVisualMediaRequest(PickVisualMedia.ImageOnly))
                            }) {
                                Text("从相册选择")
                            }
                        else Text("当前账号或服务暂未开放头像上传。")
                        if (current != null)
                            TextButton({ removing = true }) {
                                Text("移除头像", color = MaterialTheme.colorScheme.error)
                            }
                    }
                }
            },
            confirmButton = {
                if (removing || photo != null)
                    TextButton(
                        {
                            task {
                                if (removing)
                                    Api.delete(avatarPath, JSONObject(), ifMatch = "\"$revision\"")
                                else
                                    withContext(Dispatchers.IO) {
                                        val bytes =
                                            ByteArrayOutputStream().use {
                                                check(
                                                    photo!!.compress(
                                                        Bitmap.CompressFormat.JPEG,
                                                        92,
                                                        it,
                                                    )
                                                )
                                                it.toByteArray()
                                            }
                                        uploadPortrait(bytes, revision)
                                    }
                                info = Api.get(avatarPath)
                                onChanged()
                                show = false
                                removing = false
                                photo = null
                            }
                        },
                        enabled = !busy,
                    ) {
                        Text(if (removing) "移除" else "保存")
                    }
            },
            dismissButton = {
                TextButton(
                    {
                        photo = null
                        show = false
                        removing = false
                    },
                    enabled = !busy,
                ) {
                    Text("取消")
                }
            },
        )
}

@Composable
internal fun EditHiker(
    profile: JSONObject,
    look: Look,
    close: () -> Unit,
    changed: () -> Unit,
    save: (JSONObject) -> Unit,
) {
    val owner = Api.userId ?: return
    val scope = rememberCoroutineScope()
    var name by remember { mutableStateOf(profile.optString("nickname")) }
    var bio by remember { mutableStateOf(profile.optString("bio")) }
    var pub by remember { mutableStateOf(profile.optBoolean("is_public")) }
    var busy by remember { mutableStateOf(false) }
    var warning by remember { mutableStateOf("") }
    val offset = remember { Animatable(1f) }
    LaunchedEffect(Unit) { offset.animateTo(0f, spring(.9f, 385f)) }
    val tint = if (isSystemInDarkTheme()) Color(0xff121214) else Color(0xfff2f2f7)
    BackHandler { if (!busy) close() }
    Box(
        Modifier.fillMaxSize().background(Color.Black.copy(.25f)).clickable(
            remember { androidx.compose.foundation.interaction.MutableInteractionSource() },
            null,
            enabled = !busy,
        ) {
            close()
        }
    )
    Column(
        Modifier.fillMaxSize()
            .padding(top = trailInset())
            .graphicsLayer { translationY = offset.value * size.height }
            .clip(RoundedCornerShape(topStart = 35.dp, topEnd = 35.dp))
            .background(tint)
            .clickable(
                remember { androidx.compose.foundation.interaction.MutableInteractionSource() },
                null,
            ) {}
            .padding(horizontal = 16.dp)
            .imePadding()
    ) {
        Box(Modifier.fillMaxWidth().height(78.dp), contentAlignment = Alignment.Center) {
            Surface(
                Modifier.align(Alignment.CenterStart),
                shape = CircleShape,
                shadowElevation = 1.dp,
            ) {
                TextButton(close, enabled = !busy) { Text("取消", fontSize = 17.sp) }
            }
            Text("编辑资料", fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
            Surface(
                Modifier.align(Alignment.CenterEnd),
                shape = CircleShape,
                shadowElevation = 1.dp,
            ) {
                TextButton(
                    {
                        busy = true
                        scope.launch(AccountScope(owner)) {
                            try {
                                val result =
                                    Api.put(
                                        "hiking/me/profile/",
                                        JSONObject()
                                            .put("nickname", name.trim())
                                            .put("bio", bio)
                                            .put("is_public", pub),
                                    )
                                save(result)
                            } catch (e: CancellationException) {
                                throw e
                            } catch (e: Exception) {
                                warning = "保存失败，请重试"
                            } finally {
                                busy = false
                            }
                        }
                    },
                    enabled = name.isNotBlank() && !busy,
                ) {
                    Text("保存", fontSize = 17.sp)
                }
            }
        }
        Column(
            Modifier.verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(top = 27.dp, bottom = 40.dp)
        ) {
            if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
            if (warning.isNotBlank()) Text(warning, color = MaterialTheme.colorScheme.error)
            OptionsGroup("") {
                Box(Modifier.padding(horizontal = 20.dp, vertical = 14.dp)) {
                    ProfileAvatar(look, profile.optString("avatar_url"), changed)
                }
            }
            @Composable
            fun note(text: String) {
                Text(
                    text,
                    Modifier.padding(start = 20.dp, end = 16.dp, top = 8.dp, bottom = 23.dp),
                    fontSize = 13.sp,
                    lineHeight = 18.sp,
                    color = Color.Gray,
                )
            }
            note("头像与账号共用，修改后单独保存。")
            OptionsGroup("") {
                @Composable
                fun field(value: String, label: String, lines: Int, change: (String) -> Unit) {
                    BasicTextField(
                        value,
                        change,
                        Modifier.fillMaxWidth()
                            .padding(horizontal = 20.dp, vertical = 15.dp)
                            .semantics { contentDescription = label },
                        enabled = !busy,
                        textStyle =
                            TextStyle(
                                color = MaterialTheme.colorScheme.onSurface,
                                fontSize = 17.sp,
                            ),
                        singleLine = lines == 1,
                        minLines = lines,
                        cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
                        decorationBox = { inner ->
                            Box {
                                if (value.isBlank()) Text(label, color = Color.Gray)
                                inner()
                            }
                        },
                    )
                }
                field(name, "昵称", 1) { name = it.take(24) }
                HorizontalDivider(
                    Modifier.padding(horizontal = 20.dp),
                    color = Color.Gray.copy(.18f),
                )
                field(bio, "简介", 2) { bio = it.take(120) }
            }
            note("昵称最多 24 字，简介最多 120 字。")
            OptionsGroup("") {
                Row(
                    Modifier.heightIn(min = 52.dp).padding(horizontal = 20.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text("公开主页", Modifier.weight(1f), fontSize = 17.sp)
                    TrailSwitch(pub) { pub = it }
                }
            }
            note("主页默认公开。关闭后，其他人无法查看你的主页，已发布的线路仍然公开。年度数据仅自己可见。")
        }
    }
}
