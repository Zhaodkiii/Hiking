package cn.zhaodk.hiking.recording

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.SoundPool
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.VolumeOff
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.*
import androidx.compose.ui.draw.*
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.*
import androidx.lifecycle.compose.LifecycleResumeEffect
import cn.zhaodk.hiking.WalkingHiker
import cn.zhaodk.hiking.core.tr
import cn.zhaodk.hiking.explore.TrailMap
import kotlin.math.*
import kotlinx.coroutines.*
import cn.zhaodk.hiking.explore.displayPoint
import org.osmdroid.views.MapView

private class RecapAudio(context: Context) : AutoCloseable {
    private val audio = context.getSystemService(AudioManager::class.java)
    private val pool =
        SoundPool.Builder()
            .setMaxStreams(3)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
            )
            .build()
    private val sounds =
        listOf("step", "ping", "snap").associateWith { cue ->
            runCatching { context.assets.openFd("recap/Recap-$cue.wav").use { pool.load(it, 1) } }
                .getOrNull()
        }

    fun play(name: String) {
        if (audio.ringerMode != AudioManager.RINGER_MODE_NORMAL) return
        sounds[name]?.let { pool.play(it, .65f, .65f, 1, 0, 1f) }
    }

    override fun close() {
        pool.release()
    }
}

internal data class PhotoCue(val time: Double, val file: String)

internal class Recap(hike: Hike) {
    val path = ReplayPath(hike.points)
    val stops: List<Pair<Double, Mark>>
    val cues: List<PhotoCue>
    val arrival: Double
    val duration: Double

    init {
        val original =
            hike.marks
                .mapNotNull { mark -> path.fraction(mark)?.let { it to mark } }
                .sortedBy { it.first }
        val photos =
            original.mapNotNull { (fraction, mark) ->
                mark.photos.firstOrNull()?.let { Triple(fraction, it, mark.id) }
            }
        val middle = photos.filter { abs(it.first - 0.5) <= 0.20 }
        val closest = photos.minByOrNull { abs(it.first - 0.5) }
        // Delay an early highlight until the shutter cue without moving its actual map pin.
        stops =
            if (middle.isEmpty() && closest != null && closest.first < .5) {
                original
                    .map { if (it.second.id == closest.third) .5 to it.second else it }
                    .sortedBy { it.first }
            } else original
        cues =
            buildList {
                    if (closest != null) {
                        val first = path.cue(if (middle.isEmpty()) 0.5 else closest.first)
                        add(PhotoCue(first, closest.second))
                        middle
                            .firstOrNull {
                                it.second != closest.second &&
                                    abs(path.cue(it.first) - first) >= path.walk * 0.3
                            }
                            ?.let { add(PhotoCue(path.cue(it.first), it.second)) }
                    }
                }
                .sortedBy { it.time }
        arrival = path.walk + cues.size * 2.65
        duration = arrival + 1.35
    }

    data class Frame(
        val progress: Double,
        val photo: String?,
        val resting: Boolean,
        val celebration: Double,
        val poseTime: Double?,
    )

    fun frame(time: Double): Frame {
        var walk = time
        var photo: String? = null
        var poseTime: Double? = null
        for (cue in cues) {
            if (walk < cue.time) break
            if (walk < cue.time + 2.65) {
                val age = walk - cue.time
                if (age >= 0.92 && age < 2.39) photo = cue.file
                poseTime = age
                walk = cue.time
                break
            }
            walk -= 2.65
        }
        val progress = if (time >= arrival) 1.0 else path.progress(walk)
        return Frame(
            progress,
            photo,
            poseTime != null || path.summit == progress || progress >= 1,
            ((time - arrival) / 1.35).coerceIn(0.0, 1.0),
            poseTime,
        )
    }
}

@Composable
internal fun HikeReplay(hike: Hike, finish: () -> Unit) {
    val context = LocalContext.current
    val prefs = remember { context.getSharedPreferences("recording.preferences", 0) }
    var sound by remember { mutableStateOf(prefs.getBoolean("recapSound", true)) }
    val audio = remember { RecapAudio(context) }
    DisposableEffect(Unit) { onDispose { audio.close() } }
    val latestFinish by rememberUpdatedState(finish)
    var timeline by remember(hike.id) { mutableStateOf<Recap?>(null) }
    var resumed by remember { mutableStateOf(false) }
    var seconds by remember { mutableDoubleStateOf(0.0) }
    var map by remember { mutableStateOf<MapView?>(null) }
    val profile = remember(hike.points) { Profile(hike.points) }
    val guide = remember(hike.points) { hike.points.lines() }
    LaunchedEffect(hike.id) {
        timeline = withContext(Dispatchers.Default) { runCatching { Recap(hike) }.getOrNull() }
        if (timeline == null) latestFinish()
    }
    LifecycleResumeEffect(Unit) {
        resumed = true
        onPauseOrDispose { resumed = false }
    }
    val recap = timeline
    LaunchedEffect(recap, resumed, map) {
        if (recap != null && resumed && map != null) {
            val offset = seconds
            val start = withFrameNanos { it }
            while (seconds < recap.duration) {
                withFrameNanos { frame -> seconds = offset + (frame - start) / 1e9 }
                delay(18)
            }
            latestFinish()
        }
    }
    val frame = recap?.frame(seconds)
    val progress = frame?.progress ?: 0.0
    val visibleCount =
        recap
            ?.stops
            ?.indexOfFirst {
                (it.first - progress) * recap.path.length > .01 ||
                    frame?.poseTime != null &&
                        it.second.photos.isNotEmpty() &&
                        abs(it.first - progress) * recap.path.length < 1
            }
            ?.takeIf { it >= 0 } ?: (recap?.stops?.size ?: 0)
    val markers =
        remember(recap, visibleCount) {
            recap?.stops?.take(visibleCount)?.map { it.second }?.pins().orEmpty()
        }
    LaunchedEffect(frame?.photo) {
        if (resumed && sound && frame?.photo != null) audio.play("snap")
    }
    val arrived = frame?.progress == 1.0
    LaunchedEffect(arrived) { if (resumed && sound && arrived) audio.play("ping") }
    LaunchedEffect((seconds * 2.8).toInt()) {
        if (sound && resumed && frame?.resting == false) audio.play("step")
    }
    Box(Modifier.fillMaxSize().background(Mist)) {
        TrailMap(
            Modifier.fillMaxSize(),
            reference = guide,
            pins = markers,
            attributionBottom = 177,
            onMapReady = { map = it },
        )
        val host = map
        if (recap != null && frame != null && host != null && host.width > 0 && host.height > 0) {
            ReplayLayer(host, recap.path, frame, seconds)
        }
        if (recap != null && host != null && frame?.photo != null && frame.poseTime != null)
            ReplayPhoto(host, recap.path, frame.photo, progress, frame.poseTime)
        Column(
            Modifier.fillMaxSize()
                .systemBarsPadding()
                .padding(horizontal = 14.dp)
                .padding(top = 8.dp, bottom = 18.dp),
            verticalArrangement = Arrangement.SpaceBetween,
        ) {
            Row(
                Modifier.fillMaxWidth()
                    .background(Frost, CircleShape)
                    .padding(horizontal = 18.dp)
                    .heightIn(min = 48.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.Default.CheckCircle, null, tint = Pine)
                Text(
                    tr(" 徒步已保存", " Hike saved"),
                    Modifier.weight(1f),
                    color = Pine,
                    fontWeight = FontWeight.Bold,
                    fontSize = 17.sp,
                )
                IconButton(
                    onClick = {
                        sound = !sound
                        prefs.edit().putBoolean("recapSound", sound).apply()
                    }
                ) {
                    Icon(
                        if (sound) Icons.AutoMirrored.Filled.VolumeUp
                        else Icons.AutoMirrored.Filled.VolumeOff,
                        tr("回放音效", "Replay sound"),
                        tint = Pine,
                    )
                }
                TextButton(onClick = finish) {
                    Text(tr("跳过", "Skip"), fontWeight = FontWeight.Bold)
                }
            }
            Row(
                Modifier.fillMaxWidth().background(Frost, RoundedCornerShape(24.dp)).padding(18.dp),
                horizontalArrangement = Arrangement.spacedBy(16.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    "%.2f km".format(hike.totals.meters * progress / 1000),
                    fontSize = 25.sp,
                    fontWeight = FontWeight.Bold,
                    color = Pine,
                    maxLines = 1,
                )
                Box(Modifier.weight(1f)) {
                    if (profile.samples.size > 1)
                        AltitudeChart(profile, compact = true, progress = progress.toFloat())
                    else
                        LinearProgressIndicator(
                            progress = { progress.toFloat() },
                            Modifier.fillMaxWidth(),
                        )
                }
            }
        }
    }
}

@Composable
private fun ReplayLayer(host: MapView, path: ReplayPath, frame: Recap.Frame, time: Double) {
    val pose = path.pose(frame.progress)
    val projection = host.projection
    val cursor = projection.toPixels(host.displayPoint(pose.point.first, pose.point.second), null)
    val density = LocalDensity.current
    val cheer = frame.celebration * 1.35
    val jump = jumpHeight(cheer)
    val scale = actorScale(frame.poseTime, frame.celebration)
    Canvas(Modifier.fillMaxSize()) {
        val route = Path()
        val pixel = android.graphics.Point()
        var segment = -1
        // Bound draw work for long imports. Never bridge actual gaps.
        val stride = max(1, path.edges.size / 3500)
        for (index in 0..pose.index) {
            val edge = path.edges[index]
            if (edge.segment != segment) {
                projection.toPixels(host.displayPoint(edge.a.lat, edge.a.lon), pixel)
                route.moveTo(pixel.x.toFloat(), pixel.y.toFloat())
                segment = edge.segment
            }
            if (index == pose.index) route.lineTo(cursor.x.toFloat(), cursor.y.toFloat())
            else if (index % stride == 0 || path.edges[index + 1].segment != segment) {
                projection.toPixels(host.displayPoint(edge.b.lat, edge.b.lon), pixel)
                route.lineTo(pixel.x.toFloat(), pixel.y.toFloat())
            }
        }
        drawPath(
            route,
            Color.White,
            style = Stroke(8.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round),
        )
        drawPath(
            route,
            Pine,
            style = Stroke(5.dp.toPx(), cap = StrokeCap.Round, join = StrokeJoin.Round),
        )
        val feet = Offset(cursor.x.toFloat(), cursor.y.toFloat())
        drawOval(
            Color.Black.copy(alpha = (.20 - .12 * jump).toFloat()),
            feet - Offset(19.dp.toPx(), 3.dp.toPx()),
            androidx.compose.ui.geometry.Size(38.dp.toPx(), 6.dp.toPx()),
        )
        val flash = max(0.0, 1.0 - abs((frame.poseTime ?: 0.0) - .92) / .09)
        if (flash > 0)
            drawCircle(
                Color.White.copy(alpha = flash.toFloat()),
                14.dp.toPx(),
                feet - Offset(0f, (59 * scale).dp.toPx()),
            )
        val burst = ((cheer - .33) / .78).coerceIn(0.0, 1.0)
        if (burst > 0 && burst < 1)
            for (i in 0..6) {
                val angle = (i - 3) * .48
                val radius = 30 + 54 * (1 - (1 - burst).pow(2))
                val pos =
                    feet +
                        Offset(
                            (sin(angle) * radius).dp.toPx(),
                            (-82 - cos(angle) * radius + 24 * burst * burst).dp.toPx(),
                        )
                val tone =
                    (if (i % 2 == 0) Leaf else Color(0xffffca3a)).copy(
                        alpha = min(1.0, (1 - burst) * 3).toFloat()
                    )
                val half = 4.dp.toPx()
                drawLine(tone, pos - Offset(half, 0f), pos + Offset(half, 0f), 2.dp.toPx())
                drawLine(tone, pos - Offset(0f, half), pos + Offset(0f, half), 2.dp.toPx())
            }
        drawCircle(Color.White, 7.dp.toPx(), Offset(cursor.x.toFloat(), cursor.y.toFloat()))
        drawCircle(Color(0xffff9500), 4.dp.toPx(), Offset(cursor.x.toFloat(), cursor.y.toFloat()))
    }
    val rise =
        if (frame.celebration > 0) 18 * jump
        else if (frame.resting) 0.0 else 2 * abs(sin(time * 8.8))
    val x = cursor.x - with(density) { 29.dp.roundToPx() }
    val y = cursor.y - with(density) { (86 + rise).dp.roundToPx() }
    val bearing = if (frame.resting) 0f else if (pose.heading >= 0) 34f else -34f
    val phase = if (frame.resting) 0f else ((time * 1.4) % 1).toFloat()
    WalkingHiker(
        Modifier.offset { IntOffset(x, y) }
            .size(58.dp, 89.dp)
            .graphicsLayer {
                transformOrigin = TransformOrigin(.5f, 1f)
                scaleX = scale.toFloat()
                scaleY = scale.toFloat()
            },
        phase,
        bearing,
        frame.celebration > 0.0,
    )
}
