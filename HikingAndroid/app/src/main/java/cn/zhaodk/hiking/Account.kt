package cn.zhaodk.hiking

import android.content.Context
import androidx.compose.animation.*
import androidx.compose.animation.core.*
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.*
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.*
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.*
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.*
import androidx.credentials.CredentialManager
import androidx.credentials.GetCredentialRequest
import cn.zhaodk.hiking.core.*
import com.google.android.libraries.identity.googleid.*
import java.security.*
import java.util.*
import kotlinx.coroutines.*
import org.json.*

internal const val policy = "https://dreamwhale.top/legal/privacy/"
internal const val terms = "https://dreamwhale.top/legal/terms/"

private suspend fun googleLogin(context: Context) {
    val verifier =
        Base64.getEncoder().encodeToString(ByteArray(32).apply { SecureRandom().nextBytes(this) })
    val bind = "${BuildConfig.ACCOUNT_BUNDLE}:${Api.deviceId}:$verifier"
    val nonce =
        Base64.getEncoder()
            .encodeToString(MessageDigest.getInstance("SHA-256").digest(bind.toByteArray()))
    val option =
        GetSignInWithGoogleOption.Builder(BuildConfig.GOOGLE_CLIENT).setNonce(nonce).build()
    val response =
        try {
            CredentialManager.create(context)
                .getCredential(
                    context,
                    GetCredentialRequest.Builder().addCredentialOption(option).build(),
                )
        } catch (e: androidx.credentials.exceptions.NoCredentialException) {
            throw ApiError(0, "no_google_account", "设备上没有可用的 Google 账号", JSONObject())
        }
    require(response.credential.type == GoogleIdTokenCredential.TYPE_GOOGLE_ID_TOKEN_CREDENTIAL)
    val idToken = GoogleIdTokenCredential.createFrom(response.credential.data).idToken
    Api.login(
        "auth/google/login/",
        Api.identity(true)
            .put("platform", "android")
            .put("id_token", idToken)
            .put("code_verifier", verifier),
    )
}

internal val phoneRegions =
    listOf(
        "CN" to "+86",
        "HK" to "+852",
        "TW" to "+886",
        "JP" to "+81",
        "KR" to "+82",
        "MO" to "+853",
        "SG" to "+65",
        "MY" to "+60",
        "TH" to "+66",
        "ID" to "+62",
        "PH" to "+63",
        "VN" to "+84",
        "US" to "+1",
        "CA" to "+1",
        "GB" to "+44",
        "DE" to "+49",
        "FR" to "+33",
        "IT" to "+39",
        "ES" to "+34",
        "PT" to "+351",
        "RU" to "+7",
        "AU" to "+61",
        "NZ" to "+64",
        "IN" to "+91",
        "AE" to "+971",
        "SA" to "+966",
        "IL" to "+972",
        "CH" to "+41",
        "SE" to "+46",
        "NO" to "+47",
        "DK" to "+45",
        "IE" to "+353",
    )

internal fun splitInternational(raw: String): Pair<String, String>? {
    val text = raw.trim()
    val digits = text.filter { it in '0'..'9' }
    val international = digits.removePrefix("00")
    if (!text.startsWith("+") && !digits.startsWith("00") && digits.length < 12) return null
    val dial =
        phoneRegions
            .map { it.second.drop(1) }
            .filter { international.startsWith(it) && international.length - it.length >= 6 }
            .maxByOrNull { it.length } ?: return null
    return ("+" + dial) to international.removePrefix(dial)
}

@Composable
fun LoginPage(close: () -> Unit) {
    val ctx = LocalContext.current
    val uri = LocalUriHandler.current
    val privacyPolicy = cn.zhaodk.hiking.explore.rememberPrivacyPolicy()
    val pref = remember { ctx.getSharedPreferences("legal", 0) }
    var agreed by remember { mutableStateOf(pref.getBoolean("agreed", false)) }
    var prompt by remember { mutableStateOf(!agreed) }
    var kind by remember { mutableStateOf("") }
    var input by remember { mutableStateOf("") }
    var otp by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var waiting by remember { mutableIntStateOf(0) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    var country by rememberSaveable {
        mutableStateOf(
            phoneRegions.firstOrNull { it.first == Locale.getDefault().country }?.first ?: "CN"
        )
    }
    val dial = phoneRegions.first { it.first == country }.second
    val phone = kind == "phone"
    val region = if (phone) dial else ""
    val primary = MaterialTheme.colorScheme.primary
    val focus = LocalFocusManager.current
    val accent = Color(0xff095c43)
    val keyboard = LocalSoftwareKeyboardController.current
    val scope = rememberCoroutineScope()
    val bg = MaterialTheme.colorScheme.background
    val chinese = Locale.getDefault().country == "CN" || Locale.getDefault().language == "zh"
    fun run(action: suspend () -> Unit) {
        if (!agreed) {
            prompt = true
            return
        }
        if (busy) return
        busy = true
        error = ""
        scope.launch {
            try {
                action()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error =
                    when (e) {
                        is ApiError -> e.message.orEmpty()
                        is java.io.IOException -> "连接失败，请检查网络后重试"
                        else -> "未能完成登录，请重试"
                    }
            } finally {
                busy = false
            }
        }
    }
    fun fields(secret: Boolean) =
        Api.identity(secret).put(if (phone) "phone_number" else "email", region + input.trim())
    fun send() = run {
        keyboard?.hide()
        val data = Api.post("otp/$kind/request/", fields(false).put("scene", "login"))
        otp = data.getString("otp_id")
        waiting = 60
        code = ""
    }
    fun verify(value: String) = run {
        try {
            Api.login("otp/$kind/verify/", fields(true).put("otp_id", otp).put("code", value))
            close()
        } catch (e: ApiError) {
            code = ""
            throw e
        }
    }
    fun back() {
        if (busy) return
        focus.clearFocus()
        when {
            otp.isNotEmpty() -> {
                otp = ""
                code = ""
            }
            kind.isNotEmpty() -> {
                kind = ""
                input = ""
            }
            else -> close()
        }
        error = ""
    }
    LaunchedEffect(waiting) {
        if (waiting > 0) {
            delay(1000)
            waiting--
        }
    }
    androidx.activity.compose.BackHandler { if (prompt) close() else back() }
    val entrance = remember { Animatable(0f) }
    LaunchedEffect(Unit) { entrance.animateTo(1f, spring(.89f, 380f)) }
    val inset = trailInset()
    Box(
        Modifier.fillMaxSize()
            .background(Brush.horizontalGradient(listOf(Color(0xffcadce6), Color(0xffa3baca))))
    )
    BoxWithConstraints(
        Modifier.fillMaxSize()
            .padding(top = inset)
            .graphicsLayer { translationY = size.height * (1f - entrance.value) }
            .clip(RoundedCornerShape(topStart = 32.dp, topEnd = 32.dp))
            .background(bg)
            .imePadding()
    ) {
        val h = maxHeight
        val landing = kind.isEmpty()
        val page =
            when {
                landing -> 0
                otp.isEmpty() -> 1
                else -> 2
            }
        val offset = remember(page) { Animatable(if (page == 0) 0f else 1f) }
        LaunchedEffect(page) { offset.animateTo(0f, tween(310, easing = FastOutSlowInEasing)) }
        Column(
            Modifier.fillMaxSize()
                .graphicsLayer { translationX = size.width * offset.value }
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding(),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Box(
                Modifier.fillMaxWidth()
                    .height(if (landing) (h * .49f).coerceAtMost(535.dp) else 145.dp)
                    .clipToBounds()
            ) {
                if (landing) {
                    Image(
                        painterResource(R.drawable.login_dawn),
                        null,
                        Modifier.fillMaxSize(),
                        contentScale = ContentScale.Crop,
                    )
                    Box(
                        Modifier.matchParentSize()
                            .background(Brush.verticalGradient(.69f to Color.Transparent, 1f to bg))
                    )
                } else {
                    Image(
                        painterResource(R.drawable.login_dawn),
                        null,
                        Modifier.fillMaxWidth()
                            .wrapContentHeight(Alignment.Top, unbounded = true)
                            .offset(y = (-100).dp)
                            .requiredHeight(510.dp),
                        contentScale = ContentScale.FillBounds,
                        alpha = .38f,
                        colorFilter =
                            ColorFilter.colorMatrix(ColorMatrix().apply { setToSaturation(.5f) }),
                    )
                    Box(
                        Modifier.matchParentSize()
                            .background(
                                Brush.verticalGradient(0f to bg, .5f to Color.Transparent, 1f to bg)
                            )
                    )
                }
            }
            Column(
                Modifier.widthIn(max = 492.dp)
                    .fillMaxWidth()
                    .padding(horizontal = if (landing) 22.dp else 26.dp)
                    .padding(bottom = 18.dp),
                verticalArrangement = Arrangement.spacedBy(if (landing) 12.dp else 0.dp),
            ) {
                Text(
                    when {
                        otp != "" -> "输入验证码"
                        phone -> "手机号登录"
                        kind == "email" -> "邮箱登录"
                        else -> tr("在路上", "OnTrail")
                    },
                    fontSize = 32.sp,
                    lineHeight = 40.sp,
                    fontWeight = FontWeight.Bold,
                )
                val masked =
                    if (phone) "$dial " + input.take(3) + "****" + input.takeLast(4)
                    else input.take(1) + "***@" + input.substringAfter('@')
                Text(
                    when {
                        otp != "" -> "已发送至 $masked"
                        phone -> "我们将发送短信验证码"
                        kind == "email" -> "我们将发送邮箱验证码"
                        else -> tr("登录后，同步徒步记录与收藏的线路", "Sync your hikes and saved routes")
                    },
                    Modifier.padding(top = if (landing) 0.dp else 10.dp),
                    color = Color.Gray,
                    fontSize = if (landing) 15.sp else 17.sp,
                )
                Spacer(Modifier.height(if (landing) 14.dp else 30.dp))
                if (kind == "") {
                    val opts = if (chinese) listOf("phone", "email") else listOf("email", "phone")
                    if (BuildConfig.GOOGLE_CLIENT.isNotEmpty())
                        OutlinedButton(
                            {
                                run {
                                    googleLogin(ctx)
                                    close()
                                }
                            },
                            Modifier.fillMaxWidth().height(52.dp),
                        ) {
                            Image(
                                painterResource(R.drawable.google_mark),
                                null,
                                Modifier.size(22.dp),
                            )
                            Text("  " + tr("通过 Google 登录", "Continue with Google"))
                        }
                    opts.forEachIndexed { index, k ->
                        Button(
                            { kind = k },
                            Modifier.fillMaxWidth().height(54.dp),
                            colors =
                                ButtonDefaults.buttonColors(
                                    containerColor =
                                        if (index == 0) Color.Black
                                        else MaterialTheme.colorScheme.primary.copy(alpha = .08f),
                                    contentColor =
                                        if (index == 0) Color.White
                                        else MaterialTheme.colorScheme.primary,
                                ),
                            border =
                                BorderStroke(
                                    1.dp,
                                    if (index == 0) Color.DarkGray
                                    else MaterialTheme.colorScheme.primary,
                                ),
                        ) {
                            Icon(
                                if (k == "phone") Icons.Default.PhoneAndroid
                                else Icons.Default.MailOutline,
                                null,
                                Modifier.size(20.dp),
                            )
                            Text(
                                "  " +
                                    if (k == "phone") tr("手机号登录", "Continue with phone")
                                    else tr("邮箱登录", "Continue with email"),
                                fontSize = 17.sp,
                            )
                        }
                    }
                    TextButton(
                        {
                            run {
                                Api.login("auth/device/login/", Api.identity(true))
                                close()
                            }
                        },
                        Modifier.fillMaxWidth(),
                    ) {
                        Text(tr("游客模式", "Guest mode"))
                    }
                    if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
                    if (error.isNotEmpty()) Text(error, color = MaterialTheme.colorScheme.error)
                    Spacer(Modifier.height(16.dp))
                    Row(
                        Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.Center,
                    ) {
                        IconToggleButton(
                            agreed,
                            {
                                agreed = it
                                pref.edit().putBoolean("agreed", it).apply()
                            },
                            Modifier.size(34.dp),
                        ) {
                            Icon(
                                if (agreed) Icons.Default.CheckCircle
                                else Icons.Default.RadioButtonUnchecked,
                                "同意服务条款和隐私协议",
                                Modifier.size(19.dp),
                                tint = primary,
                            )
                        }
                        Text(tr("我已阅读并同意", "I agree to "), fontSize = 12.sp, color = Color.Gray)
                        Text(
                            tr("《服务条款》", "Terms"),
                            Modifier.clickable { uri.openUri(terms) },
                            color = primary,
                            fontSize = 12.sp,
                        )
                        Text(tr(" 和 ", " & "), fontSize = 12.sp, color = Color.Gray)
                        Text(
                            tr("《隐私协议》", "Privacy"),
                            Modifier.clickable { privacyPolicy() },
                            color = primary,
                            fontSize = 12.sp,
                        )
                    }
                } else if (otp.isEmpty()) {
                    var menu by remember { mutableStateOf(false) }
                    val requester = remember { FocusRequester() }
                    LaunchedEffect(kind) { requester.requestFocus() }
                    Row(
                        Modifier.fillMaxWidth().height(48.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        if (phone) {
                            Box {
                                Row(
                                    Modifier.height(48.dp).clickable(enabled = !busy) {
                                        menu = true
                                    },
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Text(dial, color = primary, fontSize = 20.sp)
                                    Icon(
                                        Icons.Default.ExpandMore,
                                        "区号",
                                        Modifier.size(20.dp),
                                        tint = primary,
                                    )
                                }
                                DropdownMenu(
                                    menu,
                                    { menu = false },
                                    modifier = Modifier.heightIn(max = 368.dp),
                                ) {
                                    phoneRegions.forEach { (cc, prefix) ->
                                        DropdownMenuItem(
                                            text = {
                                                Text(Locale("", cc).displayCountry + "  " + prefix)
                                            },
                                            onClick = {
                                                country = cc
                                                menu = false
                                                error = ""
                                            },
                                        )
                                    }
                                }
                            }
                            VerticalDivider(Modifier.height(22.dp))
                        }
                        val label = if (phone) "请输入手机号" else "请输入邮箱地址"
                        BasicTextField(
                            input,
                            { raw ->
                                error = ""
                                if (phone) {
                                    val detected = splitInternational(raw)
                                    if (detected != null) {
                                        country =
                                            phoneRegions.first { it.second == detected.first }.first
                                        input = detected.second.take(15)
                                    } else input = raw.filter { it in '0'..'9' }.take(15)
                                } else input = raw.take(128)
                            },
                            Modifier.weight(1f).focusRequester(requester).semantics {
                                contentDescription = label
                            },
                            singleLine = true,
                            enabled = !busy,
                            cursorBrush = SolidColor(primary),
                            textStyle =
                                TextStyle(
                                    color = MaterialTheme.colorScheme.onSurface,
                                    fontSize = 20.sp,
                                ),
                            keyboardOptions =
                                KeyboardOptions(
                                    keyboardType =
                                        if (phone) KeyboardType.Phone else KeyboardType.Email
                                ),
                            decorationBox = { field ->
                                Box {
                                    if (input.isEmpty())
                                        Text(label, fontSize = 20.sp, color = Color.Gray.copy(.55f))
                                    field()
                                }
                            },
                        )
                        if (input.isNotEmpty())
                            IconButton(
                                {
                                    input = ""
                                    error = ""
                                    requester.requestFocus()
                                },
                                enabled = !busy,
                            ) {
                                Icon(
                                    Icons.Default.Cancel,
                                    "清空",
                                    Modifier.size(22.dp),
                                    tint = primary.copy(.28f),
                                )
                            }
                    }
                    HorizontalDivider(color = Color.Gray.copy(.2f))
                    if (error.isNotEmpty())
                        Text(
                            "⚠  " + error,
                            Modifier.padding(top = 23.dp),
                            color = MaterialTheme.colorScheme.error,
                        )
                    Spacer(Modifier.height(30.dp))
                    Button(
                        ::send,
                        Modifier.fillMaxWidth().height(54.dp),
                        enabled =
                            !busy &&
                                if (phone) input.length >= 6
                                else
                                    android.util.Patterns.EMAIL_ADDRESS.matcher(input.trim())
                                        .matches(),
                        colors =
                            ButtonDefaults.buttonColors(
                                containerColor = accent,
                                disabledContainerColor = accent.copy(.23f),
                                contentColor = Color.White,
                                disabledContentColor = Color.White.copy(.53f),
                            ),
                    ) {
                        if (busy)
                            CircularProgressIndicator(
                                Modifier.size(18.dp),
                                color = Color.White,
                                strokeWidth = 2.dp,
                            )
                        Text("获取验证码", fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
                    }
                } else {
                    OtpDigits(code, busy, primary) { value ->
                        code = value
                        error = ""
                        if (value.length == 6) verify(value)
                    }
                    if (error.isNotEmpty())
                        Text(
                            error,
                            Modifier.padding(top = 12.dp),
                            color = MaterialTheme.colorScheme.error,
                        )
                    Spacer(Modifier.height(30.dp))
                    Row(
                        Modifier.fillMaxWidth().heightIn(min = 44.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            if (waiting == 0) "重新发送" else "重新发送 (${waiting}s)",
                            Modifier.clickable(enabled = !busy && waiting == 0) { send() }
                                .padding(vertical = 10.dp),
                            color = if (waiting > 0) Color.Gray else primary,
                            fontSize = 15.sp,
                        )
                        Spacer(Modifier.weight(1f))
                        if (busy)
                            CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                        else if (code.length == 6) TextButton({ verify(code) }) { Text("验证并登录") }
                    }
                    Text(
                        if (phone) "安全提示：验证码 5 分钟内有效，请勿泄露给他人。如未收到验证码，请检查短信是否被拦截。"
                        else "如果没有收到邮件，请检查垃圾邮件文件夹。",
                        Modifier.padding(top = 16.dp),
                        color = Color.Gray,
                        fontSize = 13.sp,
                        lineHeight = 18.sp,
                    )
                }
            }
        }
        IconButton(
            ::back,
            Modifier.padding(15.dp)
                .size(44.dp)
                .background(bg.copy(.42f), CircleShape)
                .border(.6.dp, Color.Gray.copy(.45f), CircleShape),
        ) {
            Icon(
                if (landing) Icons.Default.Close else Icons.Default.ChevronLeft,
                if (landing) "关闭" else "返回",
                Modifier.size(if (landing) 24.dp else 30.dp),
            )
        }
        var toast by remember { mutableStateOf(false) }
        LaunchedEffect(otp) {
            toast = otp.isNotEmpty()
            delay(1800)
            toast = false
        }
        androidx.compose.animation.AnimatedVisibility(
            toast,
            Modifier.align(Alignment.TopCenter).padding(top = 73.dp),
            enter = fadeIn() + slideInVertically(),
            exit = fadeOut(),
        ) {
            Surface(shape = CircleShape, shadowElevation = 8.dp) {
                Row(
                    Modifier.padding(horizontal = 15.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(
                        Icons.Default.CheckCircle,
                        null,
                        Modifier.size(19.dp),
                        tint = Color(0xff35c759),
                    )
                    Text("  验证码已发送", fontSize = 15.sp)
                }
            }
        }
    }
    ConsentPanel(prompt, close) {
        agreed = true
        prompt = false
        pref.edit().putBoolean("agreed", true).apply()
    }
}

@Composable
private fun OtpDigits(code: String, busy: Boolean, accent: Color, change: (String) -> Unit) {
    val focus = remember { FocusRequester() }
    LaunchedEffect(busy) { if (!busy) focus.requestFocus() }
    BasicTextField(
        code,
        { change(it.filter { c -> c in '0'..'9' }.take(6)) },
        Modifier.fillMaxWidth().focusRequester(focus).semantics { contentDescription = "验证码" },
        singleLine = true,
        readOnly = busy,
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword),
        cursorBrush = SolidColor(Color.Transparent),
        textStyle = TextStyle(color = Color.Transparent),
        decorationBox = { inner ->
            Box {
                inner()
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    repeat(6) { i ->
                        val active = i == code.length
                        Box(
                            Modifier.weight(1f).height(52.dp),
                            contentAlignment = Alignment.Center,
                        ) {
                            Text(code.getOrNull(i)?.toString().orEmpty(), fontSize = 25.sp)
                            if (active) Box(Modifier.size(2.dp, 25.dp).background(accent))
                            HorizontalDivider(
                                Modifier.align(Alignment.BottomCenter),
                                thickness = if (active) 2.dp else 1.dp,
                                color = if (active) accent else Color.Gray.copy(.18f),
                            )
                        }
                    }
                }
            }
        },
    )
}

@Composable
private fun ConsentPanel(prompt: Boolean, close: () -> Unit, accept: () -> Unit) {
    val uri = LocalUriHandler.current
    val privacyPolicy = cn.zhaodk.hiking.explore.rememberPrivacyPolicy()
    val visible = remember { MutableTransitionState(false) }
    visible.targetState = prompt
    AnimatedVisibility(visible, enter = fadeIn(tween(220)), exit = fadeOut(tween(210))) {
        Box(
            Modifier.fillMaxSize().background(Color.Black.copy(.16f)).clickable(
                remember { androidx.compose.foundation.interaction.MutableInteractionSource() },
                null,
            ) {},
            contentAlignment = Alignment.BottomCenter,
        ) {
            Surface(
                Modifier.padding(horizontal = 10.dp)
                    .navigationBarsPadding()
                    .padding(bottom = 8.dp)
                    .widthIn(max = 500.dp)
                    .fillMaxWidth()
                    .animateEnterExit(
                        enter = slideInVertically(spring(.92f, 390f)) { it },
                        exit = slideOutVertically(tween(200)) { it },
                    ),
                shape = RoundedCornerShape(44.dp),
                shadowElevation = 12.dp,
            ) {
                Column(
                    Modifier.verticalScroll(rememberScrollState())
                        .padding(horizontal = 24.dp)
                        .padding(top = 6.dp, bottom = 54.dp),
                    verticalArrangement = Arrangement.spacedBy(16.dp),
                ) {
                    Box(
                        Modifier.align(Alignment.CenterHorizontally)
                            .size(58.dp, 4.dp)
                            .background(Color.Gray.copy(.46f), CircleShape)
                    )
                    Text(
                        "温馨提示",
                        Modifier.fillMaxWidth(),
                        fontSize = 18.sp,
                        fontWeight = FontWeight.Bold,
                        textAlign = TextAlign.Center,
                    )
                    val muted = MaterialTheme.colorScheme.onSurface.copy(.51f)
                    Column {
                        Text(
                            "欢迎使用“在路上”。在使用前，请认真阅读并理解以下协议：",
                            fontSize = 16.sp,
                            lineHeight = 25.sp,
                            color = muted,
                        )
                        Row {
                            Text(
                                "服务条款",
                                Modifier.clickable { uri.openUri(terms) },
                                fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme.primary,
                            )
                            Text(" 、", color = muted)
                            Text(
                                "隐私协议",
                                Modifier.clickable { privacyPolicy() },
                                fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme.primary,
                            )
                        }
                    }
                    Text(
                        "使用参考线路时，请结合现场路况与标识选择行进方向。",
                        fontWeight = FontWeight.Bold,
                        lineHeight = 25.sp,
                    )
                    listOf("常用设备信息：用于检查网络环境、保障账号与数据安全。", "位置信息：用于提供与位置相关的页面展示和服务。").forEach { line
                        ->
                        Row {
                            Box(
                                Modifier.padding(top = 8.dp, end = 8.dp)
                                    .size(9.dp)
                                    .background(Color.Gray.copy(.35f), CircleShape)
                            )
                            Text(line, color = muted, lineHeight = 24.sp)
                        }
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                        TextButton(close, Modifier.weight(1f).height(48.dp)) {
                            Text(
                                "不同意",
                                color = MaterialTheme.colorScheme.onSurface,
                                fontSize = 16.sp,
                                fontWeight = FontWeight.SemiBold,
                            )
                        }
                        Button(
                            accept,
                            Modifier.weight(1f).height(48.dp),
                            colors =
                                ButtonDefaults.buttonColors(
                                    containerColor = Color(0xff095c43),
                                    contentColor = Color.White,
                                ),
                        ) {
                            Text("同意并继续", fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                        }
                    }
                }
            }
        }
    }
}

@Composable
fun PageBar(title: String, back: () -> Unit, right: @Composable RowScope.() -> Unit = {}) {
    Box(
        Modifier.padding(top = trailInset()).fillMaxWidth().height(48.dp),
        contentAlignment = Alignment.Center,
    ) {
        IconButton(
            back,
            Modifier.align(Alignment.CenterStart)
                .size(44.dp)
                .shadow(2.dp, CircleShape)
                .background(MaterialTheme.colorScheme.surface)
                .border(.6.dp, Color.Gray.copy(.24f), CircleShape),
        ) {
            Icon(
                Icons.Default.ChevronLeft,
                "返回",
                tint = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.size(30.dp),
            )
        }
        Text(title, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
        Row(Modifier.align(Alignment.CenterEnd), content = right)
    }
}

@Composable
fun Notices(back: () -> Unit, login: () -> Unit) {
    val list = remember { mutableStateListOf<JSONObject>() }
    var unread by remember { mutableStateOf(false) }
    var msg by remember { mutableStateOf("") }
    var cursor by remember { mutableStateOf("") }
    var snapshot by remember { mutableStateOf<JSONObject?>(null) }
    var selected by remember { mutableStateOf<JSONObject?>(null) }
    var refresh by remember { mutableIntStateOf(0) }
    val scope = rememberCoroutineScope()
    suspend fun load(older: Boolean) {
        msg = ""
        try {
            val data =
                Api.post(
                    "notifications/sync/",
                    JSONObject()
                        .put("mode", if (older) "older" else "bootstrap")
                        .put("unread_only", unread)
                        .apply { if (older) put("cursor", cursor) },
                )
            if (!older) list.clear()
            data.getJSONArray("items").let { a ->
                repeat(a.length()) { list.add(a.getJSONObject(it)) }
            }
            cursor = if (!data.isNull("next_cursor")) data.getString("next_cursor") else ""
            snapshot =
                JSONObject()
                    .put("upper_seq", data.getString("upper_seq"))
                    .put("filter_hash", data.getString("filter_hash"))
        } catch (e: Exception) {
            if (e !is CancellationException) msg = "暂时无法获取通知，点此重试"
        }
    }
    LaunchedEffect(unread, refresh) { if (Api.userId != null) load(false) }
    Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
        PageBar("通知中心", back) {
            TextButton(
                {
                    scope.launch {
                        runCatching {
                                Api.post(
                                    "notifications/read/",
                                    JSONObject().put("snapshot", snapshot),
                                )
                            }
                            .onSuccess { refresh++ }
                            .onFailure { msg = "操作失败，请重试" }
                    }
                },
                enabled = snapshot != null,
            ) {
                Text("全部已读")
            }
        }
        Row(
            Modifier.padding(16.dp)
                .clip(RoundedCornerShape(9.dp))
                .background(Color.Gray.copy(.13f))
                .padding(3.dp)
        ) {
            listOf("全部", "未读").forEachIndexed { i, t ->
                Box(
                    Modifier.weight(1f)
                        .clip(RoundedCornerShape(8.dp))
                        .background(
                            if (unread == (i == 1)) MaterialTheme.colorScheme.surface
                            else Color.Transparent
                        )
                        .clickable { unread = i == 1 }
                        .padding(5.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(t)
                }
            }
        }
        Column(Modifier.verticalScroll(rememberScrollState()).navigationBarsPadding()) {
            if (Api.userId == null) TextButton(login) { Text("登录后查看通知") }
            else if (msg != "") TextButton({ refresh++ }) { Text(msg) }
            else if (list.isEmpty())
                Text(if (snapshot == null) "正在加载…" else "暂无通知", Modifier.padding(25.dp))
            list.forEach { item ->
                ListItem(
                    { Text(item.optString("title"), fontWeight = FontWeight.Bold) },
                    Modifier.clickable {
                        selected = item
                        scope.launch {
                            runCatching {
                                    Api.post(
                                        "notifications/read/",
                                        JSONObject()
                                            .put("ids", JSONArray().put(item.getString("id"))),
                                    )
                                }
                                .onSuccess { refresh++ }
                                .onFailure { msg = "标记已读失败，请重试" }
                        }
                    },
                    supportingContent = { Text(item.optString("summary"), color = Color.Gray) },
                    leadingContent = {
                        Icon(Icons.Default.Notifications, null, tint = Color(0xff007aff))
                    },
                    trailingContent = {
                        Text(
                            (if (item.optBoolean("read")) "" else "🔴 ") +
                                item.optString("sort_at").substringAfter("T").take(5),
                            fontSize = 12.sp,
                        )
                    },
                )
            }
            if (cursor != "") TextButton({ scope.launch { load(true) } }) { Text("更早的通知") }
        }
    }
    selected?.let {
        AlertDialog(
            { selected = null },
            title = { Text(it.optString("title")) },
            text = { Text(it.optString("summary")) },
            confirmButton = { TextButton({ selected = null }) { Text("完成") } },
        )
    }
}

@Composable
internal fun trailInset(): Dp {
    val status = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    val height = with(LocalDensity.current) { LocalWindowInfo.current.containerSize.height.toDp() }
    return maxOf(
        status,
        when {
            height >= 810.dp -> 61.dp
            height >= 710.dp -> 46.dp
            else -> 0.dp
        },
    )
}
