package cn.zhaodk.hiking.recording

import android.Manifest
import android.annotation.SuppressLint
import android.app.*
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.hardware.*
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.*
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import cn.zhaodk.hiking.MainActivity
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.tr
import kotlin.math.abs
import kotlin.math.max
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow

internal fun Context.allowed(permission: String) =
    ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED

private const val CHANNEL = "hiking.recording"
private const val NOTIFICATION = 18286
private const val PAUSE = "cn.zhaodk.hiking.PAUSE"

internal data class RecordingState(
    val owner: String? = null,
    val hike: Hike? = null,
    val current: Fix? = null,
    val warning: String? = null,
    val routeStatus: String = "",
    val offCourseTarget: Pair<Double, Double>? = null,
    val routeProgress: RouteProgress? = null,
    val saved: Hike? = null,
    val busy: Boolean = false,
    val diagnosing: Boolean = false,
)

/**
 * One writer for GPS batches, UI commands and pause notifications. No component keeps the only copy
 * of an activity in a ViewModel. An interrupted process reopens paused.
 */
internal object Recorder {
    private val thread =
        HandlerThread("HikeWriter", Process.THREAD_PRIORITY_BACKGROUND).apply { start() }
    val handler = Handler(thread.looper)
    val state = MutableStateFlow(RecordingState())
    private var service: HikingRecordingService? = null
    private var store: Store? = null
    private var filter: FixFilter? = null
    private var deviation: Deviation? = null
    private var guide: RouteGuide? = null
    private var startedElapsed = 0L
    private var initialActive = 0L
    private var pending: Hike? = null
    private var pendingFixes: List<TrackPoint> = emptyList()
    private var diagnoseNext = false
    private var journal: RecordingDiagnostics? = null

    fun stopDiagnostics(context: Context, id: String) {
        val app = context.applicationContext
        handler.post {
            if (state.value.hike?.id != id) return@post
            journal = null
            diagnoseNext = false
            RecordingDiagnostics.clear(app, id)
            state.value = state.value.copy(diagnosing = false)
        }
    }

    fun loadImported(context: Context, source: Hike, done: (Boolean) -> Unit) {
        val db = Store.get(context)
        handler.post {
            val ok =
                runCatching {
                        require(
                            source.imported &&
                                source.complete &&
                                source.owner == Api.userId.orEmpty()
                        )
                        require(
                            service == null && pending == null && db.draft(source.owner) == null
                        )
                        val now = System.currentTimeMillis()
                        val hike =
                            Hike(
                                owner = source.owner,
                                points = source.points,
                                totals = source.totals,
                                start = now,
                                checkpoint = now,
                                pauseReason = "已载入 GPX 轨迹",
                                marks =
                                    source.marks.map {
                                        it.copy(
                                            id = java.util.UUID.randomUUID().toString(),
                                            photos = emptyList(),
                                            time = it.time.takeIf { stamp -> stamp > 0 } ?: now,
                                        )
                                    },
                            )
                        db.save(hike)
                        store = db
                        pendingFixes = emptyList()
                        journal = null
                        deviation = null
                        state.value = RecordingState(owner = hike.owner, hike = hike)
                    }
                    .isSuccess
            Handler(Looper.getMainLooper()).post { done(ok) }
        }
    }

    fun prepare(context: Context, owner: String) {
        val db = Store.get(context)
        handler.post {
            store = db
            if (owner != Api.userId.orEmpty()) return@post
            if (state.value.owner == owner) return@post
            if (service != null) pauseNow("账号已切换")
            pending = null
            pendingFixes = emptyList()
            journal = null
            deviation = null
            state.value = RecordingState(busy = true)
            runCatching { db.draft(owner) }
                .onSuccess { saved ->
                    val draft =
                        if (saved != null && saved.pauseReason == null)
                            saved.copy(pauseReason = "上次记录意外中断")
                        else saved
                    state.value =
                        RecordingState(
                            owner = owner,
                            hike = draft,
                            current = draft?.points?.lastOrNull()?.fix,
                        )
                }
                .onFailure { state.value = RecordingState(warning = "无法读取上次记录，请检查本机存储") }
        }
    }

    fun begin(
        context: Context,
        owner: String,
        activity: String,
        reference: List<TrackPoint>,
        planId: String?,
        diagnostics: Boolean = false,
        referenceInfo: ReferenceInfo = ReferenceInfo(),
    ) {
        val app = context.applicationContext
        handler.post {
            val old = state.value
            if (
                old.busy ||
                    old.owner != owner ||
                    Api.userId.orEmpty() != owner ||
                    service != null ||
                    pending != null
            )
                return@post
            if (!app.allowed(Manifest.permission.ACCESS_FINE_LOCATION)) {
                state.value = old.copy(warning = "请允许精确定位后再开始记录")
                return@post
            }
            val gps = app.getSystemService(LocationManager::class.java)
            if (!gps.isProviderEnabled(LocationManager.GPS_PROVIDER)) {
                state.value = old.copy(warning = "系统定位已关闭，请先打开定位")
                return@post
            }
            state.value = old.copy(busy = true, warning = null, saved = null)
            diagnoseNext = old.hike == null && diagnostics
            pending =
                old.hike
                    ?: Hike(
                        owner = owner,
                        activity = activity,
                        reference = reference,
                        referenceInfo = referenceInfo,
                        planId = planId,
                    )
            try {
                ContextCompat.startForegroundService(
                    app,
                    Intent(app, HikingRecordingService::class.java),
                )
            } catch (_: Exception) {
                failStart()
            }
        }
    }

    fun failStart() =
        handler.post {
            pending = null
            state.value = state.value.copy(busy = false, warning = "无法启动记录服务，请检查定位权限")
        }

    fun attach(run: HikingRecordingService) =
        handler.post {
            val request = pending
            pending = null
            val current = state.value
            if (
                request == null ||
                    request.owner != Api.userId.orEmpty() ||
                    current.owner != request.owner
            ) {
                state.value = current.copy(busy = false)
                run.end()
                return@post
            }
            try {
                val now = System.currentTimeMillis()
                val next = request.copy(checkpoint = now, pauseReason = null)
                val resumed = current.hike != null
                if (resumed) store!!.commit(next, pendingFixes) else store!!.save(next)
                pendingFixes = emptyList()
                if (!resumed)
                    journal = if (diagnoseNext) RecordingDiagnostics.begin(run, next.id) else null
                service = run
                startedElapsed = SystemClock.elapsedRealtime()
                initialActive = next.activeMs
                filter =
                    FixFilter(
                        now,
                        (next.points.lastOrNull()?.segment ?: -1) + 1,
                        next.totals,
                        if (resumed) "resume" else "start",
                    )
                if (!resumed || deviation == null) {
                    deviation = Deviation(next.reference)
                    guide = RouteGuide(next.reference, next.referenceWaypoints)
                }
                state.value =
                    RecordingState(owner = next.owner, hike = next, diagnosing = journal != null)
                run.subscribe()
                handler.post(tick)
            } catch (failure: Exception) {
                if (service == run) pauseNow("无法连接定位服务")
                else {
                    state.value = current.copy(busy = false, warning = "无法写入记录，请检查剩余空间")
                    run.end()
                }
            }
        }

    private val tick =
        object : Runnable {
            override fun run() {
                val current = state.value
                val run = service ?: return
                val hike = current.hike ?: return
                if (Api.userId.orEmpty() != hike.owner) {
                    pauseNow("账号已切换")
                    return
                }
                if (!run.allowed(Manifest.permission.ACCESS_FINE_LOCATION)) {
                    pauseNow("定位权限已关闭")
                    return
                }
                val now = System.currentTimeMillis()
                val next = checkpoint(hike)
                if (now - hike.checkpoint >= 10000L) {
                    try {
                        store!!.commit(next)
                        state.value = current.copy(hike = next)
                    } catch (_: Exception) {
                        pauseNow("存储空间不足，已暂停")
                        return
                    }
                }
                run.refresh(next)
                handler.postDelayed(this, 5000)
            }
        }

    private fun checkpoint(hike: Hike) =
        hike.copy(
            checkpoint = System.currentTimeMillis(),
            activeMs =
                initialActive + (SystemClock.elapsedRealtime() - startedElapsed).coerceAtLeast(0),
        )

    fun observe(run: HikingRecordingService, fix: Fix, moving: Boolean?) {
        if (service !== run) return
        val current = state.value
        val hike = current.hike ?: return
        if (hike.owner != Api.userId.orEmpty()) {
            pauseNow("账号已切换")
            return
        }
        val now = System.currentTimeMillis()
        if (fix.time < (current.current?.time ?: hike.start) || !fix.valid || fix.time > now + 2000)
            return
        val engine = filter ?: return
        val added = engine.ingest(fix, now, moving)
        journal?.record(fix, moving, added.size, now)
        val last = current.routeStatus
        deviation?.observe(fix, now)
        val status = deviation?.status.orEmpty()
        if (status.startsWith("已偏离") && !last.startsWith("已偏离")) run.offRoute(status)
        var next = hike
        if (added.isNotEmpty()) {
            next = checkpoint(hike).copy(points = hike.points + added, totals = engine.totals)
            try {
                store!!.commit(next, added)
            } catch (_: Exception) {
                pendingFixes = added
                state.value = current.copy(hike = next)
                pauseNow("存储空间不足，已暂停")
                return
            }
        }
        state.value =
            current.copy(
                hike = next,
                current = fix,
                routeStatus = status,
                offCourseTarget = deviation?.offCourseTarget,
                routeProgress = if (status == "在线路上") guide?.progress(fix) else null,
            )
    }

    fun pause(reason: String = "徒步已暂停") = handler.post { pauseNow(reason) }

    private fun pauseNow(reason: String) {
        val run = service ?: return
        handler.removeCallbacks(tick)
        service = null
        filter = null
        val old = state.value
        old.hike?.let { hike ->
            val paused = checkpoint(hike).copy(pauseReason = reason)
            val saved =
                runCatching {
                        store!!.commit(paused, pendingFixes)
                        pendingFixes = emptyList()
                    }
                    .isSuccess
            state.value =
                old.copy(
                    hike = paused,
                    busy = false,
                    warning = if (saved) null else "未写入暂停时间，请检查剩余空间再重试。轨迹已保留至上次保存点。",
                )
        }
        run.end()
    }

    fun detached(run: HikingRecordingService) =
        handler.post { if (service === run) pauseNow("上次记录意外中断") }

    fun edit(
        id: String,
        mark: Mark? = null,
        remove: String? = null,
        activity: String? = null,
        reference: List<TrackPoint>? = null,
        referenceInfo: ReferenceInfo = ReferenceInfo(),
        onResult: ((Boolean) -> Unit)? = null,
    ) =
        handler.post {
            val old = state.value
            val hike = old.hike
            if (hike == null || hike.id != id || hike.owner != Api.userId.orEmpty() || old.busy) {
                if (onResult != null) Handler(Looper.getMainLooper()).post { onResult(false) }
                return@post
            }
            var marks = hike.marks
            if (remove != null) marks = marks.filterNot { it.id == remove }
            if (mark != null) {
                val index = marks.indexOfFirst { it.id == mark.id }
                marks =
                    if (index < 0) marks + mark
                    else marks.toMutableList().apply { set(index, mark) }
            }
            val next =
                hike.copy(
                    marks = marks,
                    activity = activity ?: hike.activity,
                    reference = reference ?: hike.reference,
                    referenceInfo = if (reference != null) referenceInfo else hike.referenceInfo,
                )
            try {
                store!!.commit(
                    next,
                    pendingFixes,
                    marksChanged = marks != hike.marks,
                    routeChanged = reference != null,
                )
                pendingFixes = emptyList()
                if (marks != hike.marks) {
                    val retained = marks.flatMap { it.photos }.toSet()
                    store!!.cleanPhotos(
                        hike.marks.flatMap { it.photos }.filterNot { it in retained }
                    )
                }
                if (reference != null) {
                    deviation = Deviation(reference)
                    guide = RouteGuide(reference, next.referenceWaypoints)
                }
                state.value =
                    old.copy(
                        hike = next,
                        routeStatus = deviation?.status.orEmpty(),
                        offCourseTarget = deviation?.offCourseTarget,
                        warning = null,
                        routeProgress = if (reference != null) null else old.routeProgress,
                    )
                if (onResult != null) Handler(Looper.getMainLooper()).post { onResult(true) }
            } catch (_: Exception) {
                state.value = old.copy(warning = "无法保存更改，请检查本机存储")
                if (onResult != null) Handler(Looper.getMainLooper()).post { onResult(false) }
            }
        }

    fun finish(id: String, atCheckpoint: Boolean = false, discard: Boolean = false) =
        handler.post {
            val old = state.value
            val hike = old.hike ?: return@post
            if (hike.id != id || old.busy || hike.owner != Api.userId.orEmpty()) return@post
            if (service != null) pauseNow("徒步已暂停")
            val draft = state.value.hike ?: return@post
            val end =
                if (atCheckpoint) draft.checkpoint
                else maxOf(draft.checkpoint, System.currentTimeMillis())
            val result = draft.copy(end = end, pauseReason = null)
            try {
                if (discard) {
                    require(draft.points.all { it.reason == "imported" })
                    store!!.delete(draft.id, draft.owner, draft = true)
                } else {
                    store!!.commit(result, pendingFixes)
                    teamAttendance.finish(result)
                }
                pendingFixes = emptyList()
                journal = null
                deviation = null
                state.value =
                    RecordingState(owner = draft.owner, saved = if (discard) null else result)
            } catch (_: Exception) {
                state.value = state.value.copy(warning = "无法完成保存，请检查本机剩余空间再重试")
            }
        }

    fun clearSaved() = handler.post { state.value = state.value.copy(saved = null) }
}

class HikingRecordingService : Service(), LocationListener, SensorEventListener {
    private val notifications by lazy { getSystemService(NotificationManager::class.java) }
    private val gps by lazy { getSystemService(LocationManager::class.java) }
    private val sensors by lazy { getSystemService(SensorManager::class.java) }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var steps: Int? = null
    private var stepsTime = 0L
    private var unchanged = 0L
    private var changed = 0L
    private var pressureTime = 0L
    private var pressureHeight = 0.0
    private var pressureAnchor: Pair<Double, Double>? = null
    private var anchorTime = 0L

    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == PAUSE) {
            Recorder.pause()
            return START_NOT_STICKY
        }
        notifications.createNotificationChannel(
            NotificationChannel(
                CHANNEL,
                tr("徒步记录", "Activity recording"),
                NotificationManager.IMPORTANCE_LOW,
            )
        )
        try {
            if (Build.VERSION.SDK_INT >= 29)
                startForeground(
                    NOTIFICATION,
                    notification(null),
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION,
                )
            else startForeground(NOTIFICATION, notification(null))
        } catch (_: Exception) {
            Recorder.failStart()
            stopSelf()
            return START_NOT_STICKY
        }
        Recorder.attach(this)
        return START_NOT_STICKY
    }

    private fun notification(hike: Hike?): Notification {
        val intent =
            Intent(this, MainActivity::class.java).apply {
                action = "cn.zhaodk.hiking.RECORD"
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
        val piFlags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        val pause = Intent(this, HikingRecordingService::class.java).setAction(PAUSE)
        val redacted =
            NotificationCompat.Builder(this, CHANNEL)
                .setSmallIcon(android.R.drawable.ic_menu_mylocation)
                .setContentTitle(tr("正在记录徒步", "Recording hike"))
                .setOngoing(true)
                .setContentIntent(PendingIntent.getActivity(this, 1, intent, piFlags))
                .build()
        return NotificationCompat.Builder(this, CHANNEL)
            .setPublicVersion(redacted)
            .setSmallIcon(android.R.drawable.ic_menu_mylocation)
            .setContentTitle(tr("正在记录徒步", "Recording hike"))
            .setContentText(
                if (hike == null) tr("正在定位", "Locating")
                else "${hike.km} km   ↗ ${hike.totals.ascent.toInt()} m"
            )
            .setWhen(System.currentTimeMillis() - (hike?.activeMs ?: 0))
            .setUsesChronometer(true)
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setContentIntent(PendingIntent.getActivity(this, 1, intent, piFlags))
            .addAction(
                android.R.drawable.ic_media_pause,
                tr("暂停", "Pause"),
                PendingIntent.getService(this, 2, pause, piFlags),
            )
            .build()
    }

    @SuppressLint("MissingPermission")
    internal fun refresh(hike: Hike) {
        runCatching { notifications.notify(NOTIFICATION, notification(hike)) }
    }

    @SuppressLint("MissingPermission")
    internal fun offRoute(status: String) {
        val channel = "hiking.deviation"
        notifications.createNotificationChannel(
            NotificationChannel(channel, "偏航提醒", NotificationManager.IMPORTANCE_HIGH)
        )
        runCatching {
            notifications.notify(
                NOTIFICATION + 1,
                NotificationCompat.Builder(this, channel)
                    .setSmallIcon(android.R.drawable.ic_dialog_alert)
                    .setContentTitle(status)
                    .setContentIntent(notification(null).contentIntent)
                    .setAutoCancel(true)
                    .setTimeoutAfter(30_000)
                    .build(),
            )
        }
    }

    @SuppressLint("MissingPermission")
    internal fun subscribe() {
        gps.requestLocationUpdates(
            LocationManager.GPS_PROVIDER,
            1000,
            0f,
            this,
            Recorder.handler.looper,
        )
        fun sensor(type: Int) {
            sensors.getDefaultSensor(type)?.let {
                sensors.registerListener(
                    this,
                    it,
                    SensorManager.SENSOR_DELAY_NORMAL,
                    Recorder.handler,
                )
            }
        }
        sensor(Sensor.TYPE_PRESSURE)
        if (Build.VERSION.SDK_INT < 29 || allowed(Manifest.permission.ACTIVITY_RECOGNITION))
            sensor(Sensor.TYPE_STEP_COUNTER)
        val initial = Api.userId
        scope.launch { Api.session.collect { if (initial != Api.userId) Recorder.pause("账号已切换") } }
    }

    internal fun end() {
        scope.coroutineContext.cancelChildren()
        runCatching { gps.removeUpdates(this) }
        sensors.unregisterListener(this)
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        scope.cancel()
        runCatching { gps.removeUpdates(this) }
        sensors.unregisterListener(this)
        Recorder.detached(this)
        super.onDestroy()
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    override fun onSensorChanged(event: SensorEvent) {
        val time = event.timestamp / 1_000_000
        when (event.sensor.type) {
            Sensor.TYPE_STEP_COUNTER -> {
                val count = event.values.first().toInt()
                if (steps != count) {
                    if (steps != null) changed = time
                    unchanged = time
                }
                steps = count
                stepsTime = time
            }
            Sensor.TYPE_PRESSURE -> {
                pressureHeight =
                    SensorManager.getAltitude(
                            SensorManager.PRESSURE_STANDARD_ATMOSPHERE,
                            event.values.first(),
                        )
                        .toDouble()
                pressureTime = time
            }
        }
    }

    override fun onLocationChanged(location: Location) {
        val p = location
        val time = p.elapsedRealtimeNanos / 1_000_000
        var moving: Boolean? =
            when {
                steps == null || time - stepsTime !in 0L..3000 -> null
                time - changed in 0L..3000 -> true
                time - unchanged >= 15_000 -> false
                else -> null
            }
        val vacc = p.verticalAccuracyMeters.toDouble().takeIf { p.hasVerticalAccuracy() }
        var height = p.altitude.takeIf { p.hasAltitude() }
        if (
            height != null &&
                vacc != null &&
                vacc in 0.0..15.0 &&
                pressureHeight.isFinite() &&
                time - pressureTime in 0L..2000
        ) {
            val prior = pressureAnchor
            if (prior != null && time - anchorTime in 0L..10_000) {
                val delta = pressureHeight - prior.first
                if (abs(delta) <= max(2.0, (time - anchorTime) * 0.0015)) {
                    val estimate = prior.second + delta
                    val residual = height - estimate
                    height = estimate + if (abs(residual) < 8) residual * 0.03 else 0.0
                    if (abs(delta) > 0.5 && moving == false) moving = null
                }
            }
            pressureAnchor = pressureHeight to height
            anchorTime = time
        } else pressureAnchor = null
        Recorder.observe(
            this,
            Fix(
                p.latitude,
                p.longitude,
                p.time,
                p.accuracy.toDouble().takeIf { p.hasAccuracy() } ?: -1.0,
                height,
                vacc,
                p.speed.toDouble().takeIf { p.hasSpeed() },
                p.speedAccuracyMetersPerSecond.toDouble().takeIf { p.hasSpeedAccuracy() },
                p.bearing.toDouble().takeIf { p.hasBearing() },
                p.bearingAccuracyDegrees.toDouble().takeIf { p.hasBearingAccuracy() },
            ),
            moving,
        )
    }

    override fun onProviderDisabled(provider: String) {
        Recorder.pause("系统定位已关闭")
    }

    override fun onProviderEnabled(provider: String) = Unit

    @Deprecated("Legacy location callback")
    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) = Unit
}
