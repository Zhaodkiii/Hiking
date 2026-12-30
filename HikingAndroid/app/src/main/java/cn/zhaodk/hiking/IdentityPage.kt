package cn.zhaodk.hiking

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.zhaodk.hiking.core.*
import kotlinx.coroutines.*
import org.json.*

private fun String.label() =
    when (this) {
        "phone" -> "手机号"
        "email" -> "邮箱登录"
        "apple" -> "Apple 登录"
        "google" -> "Google 登录"
        else -> this
    }

internal fun currentLoginMethod(): String {
    val data = Api.session.value ?: return "未登录"
    return data.optString("android_login_method").ifBlank {
        when (data.optString("sign_in_method")) {
            "phone" -> "手机号验证码"
            "email" -> "邮箱验证码"
            "apple" -> "Apple"
            "google" -> "Google"
            else -> "已登录"
        }
    }
}

@Composable
fun IdentityPage(back: () -> Unit) {
    val owner =
        Api.userId
            ?: run {
                LaunchedEffect(Unit) { back() }
                return
            }
    val scope = rememberCoroutineScope()
    val ctx = LocalContext.current
    val auth by Api.session.collectAsState()
    var account by remember { mutableStateOf(false) }
    var signOut by remember { mutableStateOf(false) }
    var copied by remember { mutableStateOf(false) }
    val username = auth?.optString("display_name").orEmpty().ifBlank { "—" }
    val date = auth?.optLong("android_login_at") ?: 0L
    val formatted =
        if (date > 0)
            java.time.Instant.ofEpochMilli(date)
                .atZone(java.time.ZoneId.systemDefault())
                .format(java.time.format.DateTimeFormatter.ofPattern("M月d日 HH:mm"))
        else "—"
    LaunchedEffect(copied) {
        if (copied) {
            delay(2000)
            copied = false
        }
    }
    var rows by remember { mutableStateOf(listOf<JSONObject>()) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    var target by remember { mutableStateOf("") }
    var provider by remember { mutableStateOf("") }
    var chosen by remember { mutableStateOf("") }
    var otp by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var ticket by remember { mutableStateOf("") }
    var confirm by remember { mutableStateOf(false) }
    var hours by remember { mutableIntStateOf(24) }
    var pending by remember { mutableStateOf<JSONObject?>(null) }
    val deleting = chosen == "delete"
    val change = rows.any { it.optString("provider") == chosen && it.optBoolean("bound") }
    val purpose = if (change) "change_identity" else "bind_identity"
    val selected = if (deleting || ticket == "") provider else chosen
    val sources =
        rows.filter {
            it.optBoolean("bound") && it.optString("provider") in listOf("phone", "email")
        }
    fun reset() {
        chosen = ""
        target = ""
        otp = ""
        code = ""
        ticket = ""
        error = ""
    }
    fun run(block: suspend () -> Unit) {
        if (busy) return
        busy = true
        error = ""
        scope.launch(AccountScope(owner)) {
            try {
                block()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = (e as? ApiError)?.message ?: "请求失败，请检查网络后重试"
            } finally {
                busy = false
            }
        }
    }
    suspend fun reload() {
        val a =
            Api.get("accounts/identities/?bundle_id=" + BuildConfig.ACCOUNT_BUNDLE)
                .getJSONArray("identities")
        rows = List(a.length()) { a.getJSONObject(it) }
        provider =
            rows
                .firstOrNull {
                    it.optBoolean("bound") && it.optString("provider") in listOf("phone", "email")
                }
                ?.getString("provider")
                .orEmpty()
        pending =
            Api.get("deactivation/").takeIf {
                it.optString("state") in listOf("pending", "scheduled", "requested")
            }
    }
    LaunchedEffect(owner) { run { reload() } }
    fun proof() = Api.identity().put("provider", provider).put("purpose", purpose)
    fun requestCode() = run {
        val data =
            if (!deleting && ticket.isEmpty())
                Api.post("accounts/identity-verification/request/", proof())
            else {
                val phone = selected == "phone"
                val scene =
                    when {
                        deleting -> if (phone) "account_deactivation" else "login"
                        change -> "identity_change"
                        else -> "identity_bind"
                    }
                val payload =
                    Api.identity()
                        .put("scene", scene)
                        .put(if (phone) "phone_number" else "email", target.trim())
                if (phone) payload.put("user_id", owner.toLong())
                Api.post("otp/$selected/request/", payload)
            }
        otp = data.getString("otp_id")
        code = ""
    }
    fun applyCode() = run {
        if (ticket == "") {
            val result =
                Api.post(
                    "accounts/identity-verification/verify/",
                    proof().put("otp_id", otp).put("code", code),
                )
            ticket = result.getString("verification_ticket")
            otp = ""
            code = ""
        } else {
            val prefix = if (change) "new_" else ""
            val body =
                Api.identity()
                    .put("verification_ticket", ticket)
                    .put("provider", chosen)
                    .put(prefix + "target", target.trim())
                    .put(prefix + "otp_id", otp)
                    .put(prefix + "code", code)
            Api.post("accounts/identities/" + (if (change) "change/" else "bind/"), body)
            reset()
            reload()
        }
    }
    fun leave() {
        if (account) account = false else if (chosen != "") reset() else back()
    }
    androidx.activity.compose.BackHandler(chosen != "" || account) { leave() }
    if (signOut)
        AlertDialog(
            { signOut = false },
            title = { Text("退出登录？") },
            text = { Text("本机记录会保留在原账号下。") },
            dismissButton = { TextButton({ signOut = false }) { Text("取消") } },
            confirmButton = {
                TextButton({
                    signOut = false
                    scope.launch { runCatching { Api.logout() } }
                }) {
                    Text("退出登录", color = MaterialTheme.colorScheme.error)
                }
            },
        )
    val tint = if (isSystemInDarkTheme()) Color(0xff101512) else Color(0xfff0f5f3)
    Column(Modifier.fillMaxSize().background(tint).padding(horizontal = 16.dp)) {
        PageBar(
            when {
                account -> "账号信息"
                deleting -> "注销账号"
                chosen != "" -> chosen.label()
                else -> "账号与安全"
            },
            ::leave,
        )
        Column(
            Modifier.fillMaxSize()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .imePadding()
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(if (chosen == "") 0.dp else 14.dp),
        ) {
            if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
            if (error != "") Text(error, color = MaterialTheme.colorScheme.error)
            if (account) {
                Box(
                    Modifier.fillMaxWidth().padding(top = 20.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    ProfileAvatar(ctx.localLook(), null) {}
                }
                OptionsGroup("账号信息") {
                    Setting(Icons.Outlined.PersonOutline, "昵称", username)
                    sources.forEach { row ->
                        Setting(
                            Icons.Outlined.ContactMail,
                            row.optString("provider").label(),
                            row.optString("masked_value"),
                        )
                    }
                    Setting(Icons.Outlined.VerifiedUser, "登录方式", currentLoginMethod())
                    Setting(Icons.Outlined.Schedule, "登录时间", formatted, last = true)
                }
            } else if (chosen == "") {
                OptionsGroup("账号信息") {
                    Setting(Icons.Outlined.PersonOutline, "昵称", username) { account = true }
                    Row(
                        Modifier.fillMaxWidth()
                            .heightIn(min = 52.dp)
                            .clickable {
                                ctx.getSystemService(android.content.ClipboardManager::class.java)
                                    .setPrimaryClip(
                                        android.content.ClipData.newPlainText("账号 ID", owner)
                                    )
                                copied = true
                            }
                            .padding(horizontal = 18.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(
                            Icons.Outlined.Badge,
                            null,
                            Modifier.size(22.dp),
                            tint = MaterialTheme.colorScheme.primary,
                        )
                        Text("账号 ID", Modifier.weight(1f).padding(start = 14.dp), fontSize = 17.sp)
                        Text(owner, color = Color.Gray)
                        Icon(
                            if (copied) Icons.Outlined.Check else Icons.Outlined.ContentCopy,
                            "复制账号 ID",
                            Modifier.padding(start = 8.dp).size(18.dp),
                            tint = Color.Gray,
                        )
                    }
                }
                OptionsGroup("登录方式") {
                    if (rows.isEmpty() && !busy) TextButton({ run { reload() } }) { Text("重新加载") }
                    val sorted = rows.sortedBy { if (it.optString("provider") == "apple") 0 else 1 }
                    sorted.forEachIndexed { i, r ->
                        val type = r.getString("provider")
                        val bound = r.optBoolean("bound")
                        val enabled =
                            type in listOf("phone", "email") &&
                                (r.optBoolean("bindable") || r.optBoolean("modifiable")) &&
                                sources.isNotEmpty() &&
                                !busy
                        Setting(
                            when (type) {
                                "phone" -> Icons.Outlined.Phone
                                "email" -> Icons.Outlined.MailOutline
                                else -> Icons.Outlined.AccountCircle
                            },
                            type.label(),
                            if (bound) r.optString("masked_value") else "未绑定",
                            last = i == sorted.lastIndex,
                            tap =
                                if (enabled) {
                                    {
                                        chosen = type
                                        if (bound) provider = type
                                    }
                                } else null,
                        )
                    }
                }
                if (rows.isNotEmpty() && sources.isEmpty()) Text("请在原登录设备上验证并绑定手机号或邮箱。")
                OptionsGroup("安全管理") {
                    Setting(Icons.Outlined.Schedule, "最近登录", formatted)
                    if (pending != null)
                        Setting(Icons.Outlined.PersonOutline, "取消注销申请", last = true) {
                            run {
                                val id = pending!!.getLong("deactivation_id")
                                Api.delete("deactivation/?deactivation_id=$id")
                                reload()
                            }
                        }
                    else
                        Setting(
                            Icons.Outlined.PersonRemove,
                            "注销账号",
                            last = true,
                            tap =
                                if (sources.isNotEmpty() && !busy) {
                                    { chosen = "delete" }
                                } else null,
                        )
                }
                Spacer(Modifier.height(17.dp))
                OptionsGroup("") {
                    TextButton({ signOut = true }, Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
                        Text("退出登录", color = Color(0xffff3b30), fontSize = 17.sp)
                    }
                }
            } else {
                Text(
                    when {
                        deleting -> "注销后账号将无法继续使用，相关数据将按注销策略处理。请先导出要保留的徒步记录。"
                        ticket.isEmpty() -> "请验证已绑定的登录方式"
                        else -> "输入新的" + chosen.label()
                    }
                )
                if (ticket.isEmpty() && otp.isEmpty())
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        sources.forEach { v ->
                            val channel = v.getString("provider")
                            FilterChip(
                                provider == channel,
                                {
                                    provider = channel
                                    target = ""
                                },
                                { Text(v.getString("masked_value")) },
                            )
                        }
                    }
                if (deleting || ticket.isNotEmpty())
                    OutlinedTextField(
                        target,
                        { target = it },
                        Modifier.fillMaxWidth(),
                        label = { Text(selected.label()) },
                        enabled = otp.isEmpty() && !busy,
                        singleLine = true,
                    )
                if (deleting)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        listOf(24, 48, 72).forEach { t ->
                            FilterChip(t == hours, { hours = t }, { Text("$t 小时后") })
                        }
                    }
                Button(
                    ::requestCode,
                    enabled = !busy && (target.isNotBlank() || (!deleting && ticket.isEmpty())),
                ) {
                    Text(if (otp == "") "发送验证码" else "重新发送")
                }
                if (otp != "") {
                    OutlinedTextField(
                        code,
                        { code = it.filter(Char::isDigit).take(8) },
                        Modifier.fillMaxWidth(),
                        singleLine = true,
                        label = { Text("验证码") },
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                    )
                    Button(
                        { if (deleting) confirm = true else applyCode() },
                        enabled = !busy && code.length >= 4,
                    ) {
                        Text(if (deleting) "申请注销" else "确认验证")
                    }
                }
            }
        }
    }
    if (confirm)
        AlertDialog(
            { confirm = false },
            title = { Text("确认注销当前账号？") },
            text = { Text("将在 $hours 小时后注销并删除关联数据。此操作可能无法恢复。") },
            dismissButton = { TextButton({ confirm = false }) { Text("取消") } },
            confirmButton = {
                TextButton({
                    confirm = false
                    run {
                        Api.post(
                            "deactivation/",
                            JSONObject()
                                .put("immediate_deactivation", false)
                                .put("countdown_hours", hours)
                                .put(
                                    "verification",
                                    JSONObject()
                                        .put("type", provider)
                                        .put("code", code)
                                        .put("otp_id", otp),
                                ),
                        )
                        reset()
                        reload()
                    }
                }) {
                    Text("确认注销", color = MaterialTheme.colorScheme.error)
                }
            },
        )
}
