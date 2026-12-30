package cn.zhaodk.hiking.explore

import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import cn.zhaodk.hiking.core.*
import cn.zhaodk.hiking.recording.TrackFiles
import cn.zhaodk.hiking.recording.lines
import kotlinx.coroutines.*
import org.json.JSONArray
import org.json.JSONObject

private const val destinations = "admin/destinations/"

private fun JSONObject.strings(name: String) =
    optJSONArray(name)?.let { values -> List(values.length()) { values.getString(it) } }.orEmpty()

private val statuses = listOf("", "published", "draft", "hidden", "merged")
private val labels = listOf("全部状态", "已发布", "草稿", "已隐藏", "已合并")

@Composable
private fun Field(
    title: String,
    value: String,
    lines: Int = 1,
    edit: Boolean = true,
    change: (String) -> Unit,
) {
    OutlinedTextField(
        value,
        change,
        Modifier.fillMaxWidth(),
        readOnly = !edit,
        label = { Text(title) },
        minLines = lines,
        singleLine = lines == 1,
    )
}

@Composable
private fun Pages(path: String, render: @Composable (JSONObject) -> Unit) {
    var rows by remember(path) { mutableStateOf<List<JSONObject>>(emptyList()) }
    var cursor by remember(path) { mutableStateOf("") }
    var next by remember(path) { mutableStateOf("") }
    var busy by remember(path) { mutableStateOf(true) }
    var error by remember(path) { mutableStateOf("") }
    var reload by remember { mutableIntStateOf(0) }
    LaunchedEffect(path, cursor, reload) {
        busy = true
        error = ""
        try {
            if (cursor.isEmpty()) delay(280)
            val result =
                Api.get(path + if (cursor.isBlank()) "" else "&cursor=${Uri.encode(cursor)}")
            ensureActive()
            rows = rows + result.rows()
            next = result.text("next_cursor")
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = e.message ?: "加载失败"
        } finally {
            if (isActive) busy = false
        }
    }
    rows.forEach { item ->
        HorizontalDivider()
        render(item)
    }
    when {
        busy -> LinearProgressIndicator(Modifier.fillMaxWidth())
        error.isNotEmpty() -> TextButton({ reload++ }) { Text("$error · 重试") }
        next.isNotEmpty() -> TextButton({ cursor = next }) { Text("加载更多") }
        rows.isEmpty() -> Text("暂无数据", color = muted())
    }
}

@Composable
fun DestinationManagement(onBack: () -> Unit) {
    val owner = Api.userId ?: return
    var detail by remember(owner) { mutableStateOf<JSONObject?>(null) }
    var rights by remember(owner) { mutableStateOf<List<String>>(emptyList()) }
    var regions by remember(owner) { mutableStateOf<List<JSONObject>>(emptyList()) }
    var query by remember { mutableStateOf("") }
    var region by remember { mutableStateOf("") }
    var status by remember { mutableIntStateOf(0) }
    var boundary by remember { mutableIntStateOf(0) }
    val context = LocalContext.current
    LaunchedEffect(owner) {
        try {
            rights = Api.get("admin/hiking-capabilities/").strings("allowed_actions")
            if ("view" in rights) regions = Api.get("admin/hiking-regions/").rows()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            context.message(e.message ?: "加载失败")
        }
    }
    val row = detail
    if (row != null) {
        DestinationEditor(owner, row, rights, regions) { detail = null }
        return
    }
    BackHandler { onBack() }
    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.surface)
            .systemBarsPadding()
            .imePadding()
    ) {
        DetailHeader("地点管理", onBack) {
            if ("edit" in rights)
                IconButton({ detail = JSONObject() }) { Icon(Icons.Outlined.Add, "新建地点") }
        }
        Column(
            Modifier.verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Field("搜索名称或别名", query) { query = it.take(120) }
            Row(Modifier.horizontalScroll(rememberScrollState())) {
                ChoiceMenu(labels, status) { status = it }
                ChoiceMenu(listOf("全部边界", "有边界", "无边界"), boundary) { boundary = it }
                RegionMenu(regions, region) { region = it }
            }
            val path =
                "$destinations?q=${Uri.encode(query)}&region=${Uri.encode(region)}" +
                    (if (status > 0) "&status=${statuses[status]}" else "") +
                    (if (boundary > 0) "&has_boundary=${boundary == 1}" else "")
            if ("view" in rights)
                Pages(path) { item ->
                    Column(
                        Modifier.fillMaxWidth().clickable { detail = item }.padding(vertical = 6.dp)
                    ) {
                        Text(
                            item.optJSONObject("draft")?.text("name") ?: item.text("name"),
                            style = MaterialTheme.typography.titleMedium,
                        )
                        Text(
                            listOf(
                                    item.text("region_code"),
                                    labels.getOrNull(statuses.indexOf(item.text("status"))),
                                    "${item.optInt("published_route_count")} 条线路",
                                    "${item.optInt("review_count")} 待核查",
                                )
                                .joinToString(" · "),
                            color = muted(),
                        )
                    }
                }
        }
    }
}

@Composable
private fun RegionMenu(regions: List<JSONObject>, code: String, pick: (String) -> Unit) {
    if (regions.isNotEmpty())
        ChoiceMenu(
            listOf("全部地区") + regions.map { it.text("name") },
            regions.indexOfFirst { it.text("region_code") == code } + 1,
        ) {
            pick(regions.getOrNull(it - 1)?.text("region_code").orEmpty())
        }
}

internal fun geoSegments(lines: List<List<LatLon>>) =
    JSONArray().apply {
        lines.forEach { line ->
            put(
                JSONArray().apply {
                    line.forEach { (lat, lon) ->
                        require((lat to lon).valid())
                        put(JSONArray().put(lon).put(lat))
                    }
                }
            )
        }
    }

internal fun manualBoundary(points: List<LatLon>): JSONObject? {
    if (points.isEmpty()) return null
    require(points.distinct().size >= 3) { "请至少标注三个不同的边界点" }
    val closed = if (points.last() == points.first()) points else points + points.first()
    return JSONObject().put("type", "Polygon").put("coordinates", geoSegments(listOf(closed)))
}

private class Draft(record: JSONObject) {
    val initial = record.optJSONObject("draft") ?: record
    var name by mutableStateOf(initial.text("name"))
    var aliases by mutableStateOf(initial.strings("aliases").joinToString("，"))
    var region by mutableStateOf(initial.text("region_code"))
    var summary by mutableStateOf(initial.text("summary"))
    var lat by mutableStateOf(initial.text("center_lat"))
    var lon by mutableStateOf(initial.text("center_lon"))
    var geometry by mutableStateOf(initial.optJSONObject("geometry"))
    var points by mutableStateOf<List<LatLon>?>(null)
    var verified by mutableStateOf(initial.text("quality") == "verified")
    var source by mutableStateOf(initial.text("source_kind").ifBlank { "manual" })
    var reference by mutableStateOf(initial.text("source_ref"))
    var boundaryChanged by mutableStateOf(false)
    var dirty by mutableStateOf(false)
    val center
        get() =
            (lat.toDoubleOrNull() to lon.toDoubleOrNull()).let { (x, y) ->
                if (x != null && y != null) (x to y).takeIf { it.valid() } else null
            }

    fun field(change: () -> Unit) {
        dirty = true
        change()
    }

    fun boundary(change: () -> Unit) {
        boundaryChanged = true
        field(change)
    }

    fun manual(values: List<LatLon>) = boundary {
        points = values
        source = "manual"
        reference = ""
        verified = false
    }

    fun body(): JSONObject {
        require(name.isNotBlank() && region.isNotBlank()) { "请填写地点名称和地区代码" }
        val point = center
        require(point != null || (lat.isBlank() && lon.isBlank())) { "中心点坐标无效" }
        return JSONObject()
            .put("name", name.trim())
            .put("region_code", region.trim())
            .put("summary", summary)
            .put(
                "aliases",
                JSONArray(
                    aliases
                        .split(',', '，', '\n')
                        .map { it.trim() }
                        .filter { it.isNotEmpty() }
                        .distinct()
                ),
            )
            .put("center_lat", point?.first ?: JSONObject.NULL)
            .put("center_lon", point?.second ?: JSONObject.NULL)
    }

    fun boundaryBody(): JSONObject {
        val shape = if (points == null) geometry else manualBoundary(points.orEmpty())
        return JSONObject()
            .put("geometry", shape ?: JSONObject.NULL)
            .put("quality", if (verified) "verified" else "approximate")
            .put("source_kind", source)
            .put("source_ref", reference)
    }
}

private class Confirm(val label: String, val action: suspend (String) -> Unit)

@Composable
private fun DestinationEditor(
    owner: String,
    initial: JSONObject,
    rights: List<String>,
    regions: List<JSONObject>,
    back: () -> Unit,
) {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var record by remember { mutableStateOf(initial) }
    var draft by remember { mutableStateOf(Draft(initial)) }
    val id = record.text("id")
    val base = "$destinations$id/"
    val editing = "edit" in rights && record.text("status") != "merged"
    val published = record.text("status") == "published"
    var page by remember { mutableIntStateOf(0) }
    var busy by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    var preview by remember { mutableStateOf<JSONObject?>(null) }
    var confirm by remember { mutableStateOf<Confirm?>(null) }
    var discard by remember { mutableStateOf(false) }
    var duplicates by remember { mutableStateOf("") }
    fun close() {
        if (!busy) {
            if (draft.dirty) discard = true else back()
        }
    }
    fun replace(data: JSONObject) {
        record = data
        draft = Draft(data)
        preview = null
        page = 0
    }
    fun runAction(block: suspend () -> Unit) {
        if (busy) return
        error = ""
        busy = true
        scope.launch(AccountScope(owner)) {
            try {
                block()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error =
                    if ((e as? ApiError)?.status == 409) "版本已变化，请返回列表重新打开后核对。"
                    else e.message ?: "操作失败"
            } finally {
                busy = false
            }
        }
    }
    fun save() = runAction {
        val profile = draft.body()
        val boundary = if (draft.boundaryChanged) draft.boundaryBody() else null
        val saved =
            if (id.isEmpty()) Api.post(destinations, profile)
            else
                Api.patch(
                    base + "draft/",
                    profile.put("expected_revision", record.getInt("draft_revision")),
                )
        record = saved
        preview = null
        duplicates = saved.rows("duplicate_candidates").joinToString("、") { it.text("name") }
        val result =
            if (boundary == null) saved
            else
                Api.put(
                    "$destinations${saved.uuid("id")}/boundary-draft/",
                    boundary.put("draft_revision", saved.getInt("draft_revision")),
                )
        replace(result)
        context.message("草稿已保存")
    }
    fun request(label: String, path: String, body: JSONObject) {
        confirm =
            Confirm(label) { reason ->
                Api.post(path, body.put("reason", reason))
                preview = null
                context.message("操作成功")
                replace(Api.get(base))
            }
    }
    BackHandler { close() }
    Column(
        Modifier.fillMaxSize()
            .background(MaterialTheme.colorScheme.surface)
            .systemBarsPadding()
            .imePadding()
    ) {
        DetailHeader(if (id.isEmpty()) "新建地点" else record.text("name"), ::close) {
            if (editing) TextButton(::save, enabled = !busy && draft.dirty) { Text("保存草稿") }
        }
        if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
        if (error.isNotEmpty())
            Text(error, Modifier.padding(12.dp), color = MaterialTheme.colorScheme.error)
        if (duplicates.isNotEmpty()) Text("可能重复的地点 · $duplicates", Modifier.padding(12.dp))
        if (id.isNotBlank())
            Row(Modifier.horizontalScroll(rememberScrollState())) {
                listOf("基本资料", "边界", "预览发布", "历史", "关联线路").forEachIndexed { i, label ->
                    FilterChip(
                        selected = page == i,
                        onClick = { page = i },
                        label = { Text(label) },
                        modifier = Modifier.padding(horizontal = 4.dp),
                    )
                }
            }
        key(page) {
            Column(
                Modifier.verticalScroll(rememberScrollState()).padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                val edit = editing && !busy
                when {
                    page == 0 -> {
                        Field("地点名称", draft.name, edit = edit) {
                            draft.field { draft.name = it.take(120) }
                        }
                        if (edit)
                            RegionMenu(regions, draft.region) { draft.field { draft.region = it } }
                        Field("地区代码", draft.region, edit = edit) {
                            draft.field { draft.region = it.take(32) }
                        }
                        Field("别名，用逗号分隔", draft.aliases, edit = edit) {
                            draft.field { draft.aliases = it }
                        }
                        Field("简介", draft.summary, 3, edit) {
                            draft.field { draft.summary = it.take(4000) }
                        }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Box(Modifier.weight(1f)) {
                                Field("纬度", draft.lat, edit = edit) {
                                    draft.field { draft.lat = it }
                                }
                            }
                            Box(Modifier.weight(1f)) {
                                Field("经度", draft.lon, edit = edit) {
                                    draft.field { draft.lon = it }
                                }
                            }
                        }
                        if (id.isEmpty()) BoundaryMap(draft, edit)
                    }
                    page == 1 -> BoundaryMap(draft, edit)
                    draft.dirty -> Text("请先保存当前修改。")
                    page == 2 -> {
                        Text(
                            "线上版本 ${record.optInt("revision")} · 草稿版本 ${record.optInt("draft_revision")}"
                        )
                        if ("publish" in rights && record.text("status") != "merged") {
                            Button(
                                {
                                    runAction {
                                        preview =
                                            Api.post(
                                                base + "preview/",
                                                JSONObject()
                                                    .put(
                                                        "draft_revision",
                                                        record.getInt("draft_revision"),
                                                    ),
                                            )
                                    }
                                },
                                enabled = !busy,
                            ) {
                                Text("预览发布影响")
                            }
                            preview?.let { result ->
                                result.strings("warnings").forEach {
                                    Text(it, color = MaterialTheme.colorScheme.error)
                                }
                                listOf(
                                        "added" to "新增",
                                        "lost" to "移除",
                                        "unchanged" to "不变",
                                        "pending" to "待核查",
                                    )
                                    .forEach { (field, label) ->
                                        val rows = result.rows(field)
                                        Text(
                                            "$label ${rows.size} · " +
                                                rows.joinToString("、") { it.text("title") }
                                        )
                                    }
                                Button({
                                    request(
                                        "发布地点",
                                        base + "publish/",
                                        JSONObject()
                                            .put("draft_revision", result.optInt("draft_revision"))
                                            .put("preview_id", result.text("preview_id"))
                                            .put("base_revision", result.optInt("base_revision")),
                                    )
                                }) {
                                    Text("发布地点")
                                }
                            }
                            if (published) {
                                fun revision() =
                                    JSONObject().put("expected_revision", record.optInt("revision"))
                                TextButton({ request("隐藏地点", base + "hide/", revision()) }) {
                                    Text("隐藏地点")
                                }
                                TargetPicker(id, "合并至") { target ->
                                    request(
                                        "合并至 ${target.text("name")}",
                                        base + "merge/",
                                        revision().put("target_destination_id", target.text("id")),
                                    )
                                }
                            }
                        } else Text("当前地点不可发布")
                    }
                    page == 3 ->
                        Pages(base + "boundary-history/?limit=20") { entry ->
                            Text(
                                "版本 ${entry.optInt("revision")} · ${entry.text("operator")} · ${entry.text("published_at").take(10)}"
                            )
                            Text(entry.text("reason"))
                            entry.optJSONObject("geometry")?.let {
                                RouteLineSample(
                                    it.geometryLines(true),
                                    Modifier.fillMaxWidth().height(100.dp),
                                )
                            }
                            if (edit)
                                TextButton({
                                    request(
                                        "恢复边界到草稿",
                                        base + "restore-draft/",
                                        JSONObject()
                                            .put(
                                                "expected_revision",
                                                record.optInt("draft_revision"),
                                            )
                                            .put("boundary_revision_id", entry.text("id")),
                                    )
                                }) {
                                    Text("恢复到草稿")
                                }
                        }
                    else -> {
                        var group by remember { mutableIntStateOf(0) }
                        ChoiceMenu(listOf("已归属", "范围匹配", "待核查"), group) { group = it }
                        if ("publish_routes" in rights && published)
                            PublishRoute(owner, id, ::request)
                        Pages(
                            base + "routes/?group=" + listOf("assigned", "matched", "review")[group]
                        ) { route ->
                            Text(route.text("title"), style = MaterialTheme.typography.titleMedium)
                            Text(route.text("destination_name"))
                            if ("reassign" in rights)
                                TargetPicker(route.text("destination_id"), "调整归属") { target ->
                                    request(
                                        "调整归属至 ${target.text("name")}",
                                        "admin/routes/${route.text("id")}/reassign/",
                                        JSONObject()
                                            .put("version_id", route.text("version_id"))
                                            .put("destination_id", target.text("id")),
                                    )
                                }
                        }
                    }
                }
            }
        }
    }
    if (discard)
        AlertDialog(
            onDismissRequest = { discard = false },
            title = { Text("放弃未保存的修改？") },
            confirmButton = { TextButton(back) { Text("放弃") } },
            dismissButton = { TextButton({ discard = false }) { Text("继续编辑") } },
        )
    confirm?.let { action ->
        var reason by remember(action) { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { confirm = null },
            title = { Text(action.label) },
            text = { Field("操作原因", reason, 2) { reason = it.take(300) } },
            confirmButton = {
                TextButton(
                    {
                        confirm = null
                        runAction { action.action(reason.trim()) }
                    },
                    enabled = !busy && reason.isNotBlank(),
                ) {
                    Text("确认")
                }
            },
            dismissButton = { TextButton({ confirm = null }) { Text("取消") } },
        )
    }
}

@Composable
private fun TargetPicker(exclude: String, label: String, select: (JSONObject) -> Unit) {
    var open by remember { mutableStateOf(false) }
    var term by remember { mutableStateOf("") }
    OutlinedButton({ open = !open }) { Text(if (open) "收起" else label) }
    if (open) {
        Field("搜索已发布地点", term) { term = it.take(120) }
        if (term.isNotBlank())
            Pages("$destinations?status=published&q=${Uri.encode(term.trim())}") {
                if (it.text("id") != exclude)
                    TextButton({ select(it) }) {
                        Text("$label · ${it.text("name")} · ${it.text("region_code")}")
                    }
            }
    }
}

@Composable
private fun BoundaryMap(draft: Draft, edit: Boolean) {
    var drawing by remember { mutableStateOf(false) }
    var focus by remember { mutableStateOf<MapFocus?>(null) }
    val points = draft.points
    val lines =
        remember(points, draft.geometry) {
            if (points == null)
                runCatching { draft.geometry?.geometryLines(true) }.getOrNull().orEmpty()
            else listOf(if (points.size < 3) points else points + points.first())
        }
    val center = draft.center
    val pins =
        listOfNotNull(center?.let { MapPin("center", it, "中心点") }) +
            points.orEmpty().mapIndexed { index, point -> MapPin(index.toString(), point) }
    TrailMap(
        Modifier.fillMaxWidth().height(310.dp),
        lines = lines,
        pins = pins,
        focus = focus,
        onTap = { point ->
            if (edit) {
                if (drawing) draft.manual(points.orEmpty() + point)
                else
                    draft.field {
                        draft.lat = point.first.toString()
                        draft.lon = point.second.toString()
                    }
            }
        },
    )
    if (!edit) return
    Row(Modifier.horizontalScroll(rememberScrollState())) {
        FilterChip(!drawing, { drawing = false }, label = { Text("点按设置中心") })
        FilterChip(drawing, { drawing = true }, label = { Text("点按绘制新边界") })
        if (!points.isNullOrEmpty())
            TextButton({ draft.manual(points.dropLast(1)) }) { Text("撤销上个点") }
        TextButton({ draft.manual(emptyList()) }) { Text("清除边界") }
        TextButton({
            draft.boundary {
                draft.points = null
                draft.geometry = draft.initial.optJSONObject("geometry")
                draft.verified = draft.initial.text("quality") == "verified"
                draft.source = draft.initial.text("source_kind").ifBlank { "manual" }
                draft.reference = draft.initial.text("source_ref")
                draft.boundaryChanged = false
            }
        }) {
            Text("还原")
        }
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Checkbox(draft.verified, { draft.boundary { draft.verified = it } })
        Text("边界已核实")
    }
    var query by remember { mutableStateOf(draft.name) }
    var path by remember { mutableStateOf("") }
    Field("搜索地点边界", query) { query = it }
    Row {
        listOf(false, true).forEach { online ->
            TextButton(
                {
                    path =
                        "${destinations}boundary-search/?q=${Uri.encode(query.trim())}&online=$online"
                },
                enabled = query.isNotBlank(),
            ) {
                Text(if (online) "在线搜索 OSM" else "本地搜索")
            }
        }
    }
    if (path.isNotEmpty())
        Pages(path) { item ->
            item.optJSONObject("geometry")?.let { geometry ->
                Column(
                    Modifier.fillMaxWidth().clickable {
                        draft.boundary {
                            draft.points = null
                            draft.geometry = geometry
                            draft.verified = false
                            draft.source = "osm"
                            draft.reference = item.text("source_ref")
                            item.coords("center_")?.let {
                                draft.lat = it.first.toString()
                                draft.lon = it.second.toString()
                                focus = MapFocus(it, 12.0)
                            }
                        }
                        path = ""
                    }
                ) {
                    Text(item.text("name"))
                    Text(item.text("address"), color = muted())
                    RouteLineSample(
                        geometry.geometryLines(true),
                        Modifier.fillMaxWidth().height(100.dp),
                    )
                }
            }
        }
}

@Composable
private fun PublishRoute(owner: String, id: String, request: (String, String, JSONObject) -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var segments by remember { mutableStateOf<List<List<LatLon>>>(emptyList()) }
    var title by remember { mutableStateOf("") }
    var summary by remember { mutableStateOf("") }
    var difficulty by remember { mutableIntStateOf(0) }
    var type by remember { mutableIntStateOf(0) }
    var coverage by remember { mutableIntStateOf(0) }
    val picker =
        rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
            if (uri != null)
                scope.launch {
                    try {
                        segments =
                            withContext(Dispatchers.IO) {
                                requireNotNull(context.contentResolver.openInputStream(uri)).use {
                                    input ->
                                    TrackFiles.importRoute(input, owner, "导入线路")
                                        .points
                                        .lines()
                                        .filter { line -> line.distinct().size > 1 }
                                        .also { require(it.isNotEmpty()) }
                                }
                            }
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        context.message("文件无法读取或没有有效轨迹")
                    }
                }
        }
    OutlinedButton({ picker.launch(arrayOf("*/*")) }) { Text("导入轨迹并创建线路") }
    if (segments.isEmpty()) return
    TrailMap(Modifier.fillMaxWidth().height(240.dp), lines = segments)
    Field("线路名称", title) { title = it.take(120) }
    Field("描述", summary, 2) { summary = it.take(4000) }
    Row(Modifier.horizontalScroll(rememberScrollState())) {
        ChoiceMenu(listOf("简单", "中等", "困难", "高强度"), difficulty) { difficulty = it }
        ChoiceMenu(listOf("往返", "环线", "穿越"), type) { type = it }
        ChoiceMenu(listOf("完整轨迹", "部分轨迹"), coverage) { coverage = it }
    }
    Row {
        Button(
            {
                request(
                    "发布线路 · $title",
                    "admin/routes/",
                    JSONObject()
                        .put("destination_id", id)
                        .put("title", title.trim())
                        .put("description", summary)
                        .put("difficulty", listOf("easy", "moderate", "hard", "expert")[difficulty])
                        .put("coverage", if (coverage == 0) "complete" else "partial")
                        .put("route_type", listOf("out_and_back", "loop", "point_to_point")[type])
                        .put("segments", geoSegments(segments)),
                )
            },
            enabled = title.isNotBlank(),
        ) {
            Text("发布线路")
        }
        TextButton({ segments = emptyList() }) { Text("取消") }
    }
}
