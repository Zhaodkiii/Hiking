package cn.zhaodk.hiking.recording

import kotlin.math.*

/** Source coordinates stay WGS84. time is the fix timestamp (ms), never the callback time. */
internal data class Fix(
    val lat: Double,
    val lon: Double,
    val time: Long,
    val accuracy: Double = 0.0,
    val height: Double? = null,
    val verticalAccuracy: Double? = null,
    val speed: Double? = null,
    val speedAccuracy: Double? = null,
    val course: Double? = null,
    val courseAccuracy: Double? = null,
) {
    val valid
        get() = lat in -90.0..90.0 && lon in -180.0..180.0

    val elevation
        get() = height?.takeIf { it.isFinite() && (verticalAccuracy ?: -1.0) in 0.0..15.0 }

    fun seconds(from: Fix) = (time - from.time) / 1000.0

    fun meters(other: Fix): Double {
        val a = lat * DEG
        val b = other.lat * DEG
        val x = sin((b - a) / 2)
        val y = sin((other.lon - lon) * DEG / 2)
        return 2 * RADIUS * asin(sqrt((x * x + cos(a) * cos(b) * y * y).coerceIn(0.0, 1.0)))
    }

    fun conflicting(distance: Double, rate: Double) =
        speed != null &&
            speed >= 0 &&
            distance >= 4 &&
            rate > max(4.0, speed + max(2.0, (speedAccuracy ?: 0.0) * 2))
}

private const val DEG = PI / 180.0
private const val RADIUS = 6371008.8

internal data class TrackPoint(val segment: Int, val fix: Fix, val reason: String)

internal data class Totals(
    val meters: Double = 0.0,
    val ascent: Double = 0.0,
    val descent: Double = 0.0,
    val moving: Double = 0.0,
    val hasElevation: Boolean = false,
)

/** Same reversal hysteresis and provisional tail as HikingHeightAccumulator. */
private class HeightAccumulator {
    var older: Double? = null
    var prior: Double? = null
    var peak: Double? = null
    var direction = 0
    var provisional = 0.0
    var smoothCount = 0
    var denseCount = 0
    var previousTime: Long? = null

    fun isGap(seconds: Double, meters: Double) = denseCount >= 15 && seconds > 30 && meters > 10

    fun update(point: Fix): Pair<Double, Double> {
        val dt = previousTime?.let { (point.time - it) / 1000.0 } ?: 0.0
        previousTime = point.time
        denseCount = (denseCount + if (dt in 0.5..1.5) 1 else -3).coerceIn(0, 30)
        val value = point.elevation
        val prev = prior
        val before = older
        if (
            value == null ||
                prev == null ||
                dt > 120 ||
                (dt > 0 && dt <= 30 && abs(value - prev) >= max(12.0, dt * 0.8))
        ) {
            prior = value
            peak = value
            older = null
            direction = 0
            smoothCount = 0
            provisional = 0.0
            return 0.0 to 0.0
        }
        older = prev
        prior = value
        var up = -max(0.0, provisional)
        var down = -max(0.0, -provisional)
        provisional = 0.0
        if (before != null) {
            smoothCount =
                (smoothCount +
                        if (dt in 0.5..1.5 && abs(value - 2 * prev + before) <= 0.05) 1 else -3)
                    .coerceIn(0, 60)
            val filtered =
                if (abs(prev - before) <= 1 && abs(value - prev) <= 1) prev
                else prev.coerceIn(min(before, value), max(before, value))
            val delta = filtered - (peak ?: prev)
            if (abs(delta) >= (if (smoothCount >= 15) 0.5 else 2.5) || delta * direction > 0) {
                up += max(0.0, delta)
                down += max(0.0, -delta)
                direction = if (delta > 0) 1 else -1
                peak = filtered
            }
        }
        val tail = value - (peak ?: prev)
        if (before == null && abs(tail) >= 3 || tail * direction > 0 && abs(tail) <= 3) {
            provisional = tail
            up += max(0.0, tail)
            down += max(0.0, -tail)
        }
        return up to down
    }
}

internal class TrackMetrics(initial: Totals = Totals()) {
    var totals = initial
        private set

    private var heights = HeightAccumulator()
    private var previous: TrackPoint? = null
    private var earlier: Fix? = null

    fun gap(seconds: Double, meters: Double) = heights.isGap(seconds, meters)

    fun add(point: TrackPoint) {
        val prior = previous
        val fix = point.fix
        var distance = 0.0
        var moving = 0.0
        if (prior == null || point.segment != prior.segment) {
            earlier = null
            heights = HeightAccumulator()
        } else {
            val from = prior.fix
            val dt = fix.seconds(from)
            val meters = fix.meters(from)
            if (!gap(dt, meters)) distance = meters
            val old = earlier
            earlier = from.takeIf { dt in 0.001..30.0 }
            if (dt in 0.001..30.0) {
                val speed = meters / dt
                if (speed >= 0.3) moving = dt
                else if (speed >= 0.15 && old != null) {
                    val interval = fix.seconds(old)
                    val progress = fix.meters(old)
                    val path = from.meters(old) + meters
                    val climbed =
                        old.elevation != null &&
                            fix.elevation != null &&
                            abs(old.elevation!! - fix.elevation!!) >= 2
                    if (
                        interval > dt &&
                            interval <= 40 &&
                            progress >= path * 0.75 &&
                            progress / interval >= (if (climbed) 0.15 else 0.2)
                    )
                        moving = dt
                }
            }
        }
        val (up, down) = heights.update(fix)
        totals =
            Totals(
                totals.meters + distance,
                totals.ascent + up,
                totals.descent + down,
                totals.moving + moving,
                totals.hasElevation || fix.elevation != null,
            )
        previous = point
    }
}

private class DriftWindow {
    private val samples = mutableListOf<Fix>()
    private var center: Fix? = null

    fun suppress(point: Fix, moving: Boolean? = null): Boolean {
        val threshold = if (moving == false && point.accuracy > 10) 0.5 else 0.15
        if (moving == true || (point.speed ?: -1.0) >= threshold) {
            samples.clear()
            center = null
            return false
        }
        center?.let {
            if (point.meters(it) <= 32) return true
            center = null
            samples.clear()
        }
        if (
            samples.isNotEmpty() && abs((samples.last().height ?: 0.0) - (point.height ?: 0.0)) > 10
        )
            samples.clear()
        if (samples.size == 12) samples.removeAt(0)
        samples += point
        val first = samples.first()
        if (moving == false && point.meters(first) <= 25) return true
        if (samples.size < 4 || point.seconds(first) < 12) return false
        val radius = samples.maxOf { it.meters(first) }
        if (radius > 32) return false
        val path = samples.zipWithNext { a, b -> a.meters(b) }.sum()
        val poor = samples.all { it.accuracy > 10 || it.speed != null }
        val flat =
            samples.all {
                it.height != null && first.height != null && abs(it.height - first.height) <= 0.2
            }
        if (
            path >= max(15.0, radius * 2.2) &&
                point.meters(first) <= path * 0.3 &&
                (poor || flat && point.seconds(first) >= 30 && radius >= 6)
        ) {
            center = first
            return true
        }
        return false
    }
}

/** Isolated per recording run. Start another instance on resume, never join two segments. */
internal class FixFilter(
    private val start: Long,
    initialSegment: Int = 0,
    initial: Totals = Totals(),
    private var reason: String = "start",
) {
    private var segment = initialSegment
    private val metrics = TrackMetrics(initial)
    private var drift = DriftWindow()
    private var seen = Long.MIN_VALUE
    private var trusted = 0L
    private var corner: Fix? = null
    private var previous: Fix? = null
    private val fast = mutableListOf<Fix>()
    private var confirmed = false
    val totals
        get() = metrics.totals

    fun ingest(point: Fix, now: Long, moving: Boolean? = null): List<TrackPoint> {
        if (
            !point.valid ||
                point.accuracy !in 0.0..50.0 ||
                point.time < start ||
                point.time > now + 2000 ||
                point.time <= seen
        )
            return emptyList()
        seen = point.time
        val result = mutableListOf<TrackPoint>()
        fun accept(p: Fix, split: Boolean = false) {
            if (split) {
                segment++
                reason = "signal_recovered"
                drift = DriftWindow()
                drift.suppress(p)
            }
            val sample = TrackPoint(segment, p, reason)
            metrics.add(sample)
            previous = p
            trusted = p.time
            corner = null
            result += sample
        }
        val anchor = previous
        if (anchor == null) {
            drift.suppress(point, moving)
            accept(point)
            return result
        }
        val gap = (point.time - trusted) / 1000.0
        val elapsed = point.seconds(anchor)
        val distance = point.meters(anchor)
        val noise = (min(anchor.accuracy, point.accuracy) / 2).coerceIn(3.0, 12.0)
        if (gap > 120 || metrics.gap(gap, distance) || gap > 30 && distance > max(100.0, gap * 2)) {
            fast.clear()
            confirmed = false
            accept(point, true)
            return result
        }
        val speed = distance / max(gap, min(5.0, elapsed))
        val inconsistent = point.conflicting(distance, speed)
        val suspect = speed >= 15 || speed >= 4 && (distance >= 12 || inconsistent)
        if (suspect || fast.isNotEmpty()) {
            corner = null
            if (
                confirmed &&
                    !inconsistent &&
                    gap <= 5 &&
                    speed >= 12 &&
                    speed < 100 &&
                    distance >= noise
            ) {
                accept(point)
                return result
            }
            if (fast.isNotEmpty()) {
                val first = fast.first()
                val step = point.meters(fast.last())
                val dt = point.seconds(fast.last())
                val radius = first.meters(anchor)
                val retreating =
                    distance <= max(noise, elapsed * 4) && step > distance * 2 ||
                        radius >= 12 && distance < radius * 0.65 && step >= radius * 0.4
                if (retreating || dt > 5 || step / dt > 100) {
                    fast.clear()
                    confirmed = false
                } else {
                    fast += point
                    val age = point.seconds(first)
                    val path = radius + fast.zipWithNext { a, b -> a.meters(b) }.sum()
                    val retreat = distance < path * 0.75
                    val stalled = radius >= 12 && distance < radius * 1.2
                    if (
                        (retreat || stalled) && age < 8 && fast.size < 12 ||
                            fast.size < 3 && age < 5
                    )
                        return result
                    val firstSpeed = radius / first.seconds(anchor)
                    val following = point.meters(first) / age
                    var prior: Fix = anchor
                    var restart = -1
                    for ((i, sample) in fast.withIndex()) {
                        val delta = sample.meters(prior)
                        val rate = delta / sample.seconds(prior)
                        if (
                            sample.conflicting(delta, rate) &&
                                delta >= 12 &&
                                (rate > max(8.0, following * 1.5) || i > 0)
                        )
                            restart = i
                        prior = sample
                    }
                    val from = max(0, restart)
                    accept(
                        fast[from],
                        restart >= 0 ||
                            firstSpeed > max(35.0, following * 4) ||
                            stalled ||
                            retreat ||
                            firstSpeed > 100,
                    )
                    for (i in from + 1 until fast.size) {
                        if (fast[i].meters(previous!!) >= noise) accept(fast[i])
                    }
                    confirmed = restart < 0 && following >= 12
                    fast.clear()
                    return result
                }
            }
            if (suspect) {
                confirmed = false
                fast += point
                return result
            }
        }
        confirmed = false
        trusted = point.time
        if (drift.suppress(point, moving)) {
            corner = null
            return result
        }
        val bend = corner
        if (bend != null && bend.accuracy <= 5 && point.seconds(bend) <= 5) {
            val incoming = bend.meters(anchor)
            val outgoing = bend.meters(point)
            if (
                incoming >= 1.5 &&
                    outgoing >= 1.5 &&
                    incoming + outgoing > distance * 1.2 &&
                    max(bend.speed ?: -1.0, point.speed ?: -1.0) >= 0.5
            ) {
                accept(bend)
                trusted = point.time
            }
        }
        corner = null
        val displacement = point.meters(previous!!)
        val dt = point.seconds(previous!!)
        val supported =
            dt in 6.0..15.0 &&
                point.accuracy <= 5 &&
                (point.speed ?: -1.0) in 0.15..0.6 &&
                displacement >= 2 &&
                abs(displacement / dt - point.speed!!) <= 0.15
        if (displacement >= noise || supported) accept(point)
        else if (displacement >= 1.5 && point.accuracy <= 5) corner = point
        return result
    }
}

/** Arrival and departure hysteresis mirrors HikingReferenceDeviation. */
internal class Deviation(private val reference: List<TrackPoint>) {
    private var arrived = false
    private var outside = false
    private var latest: Long? = null
    private var first = 0L
    private var observations = 0
    var offCourseTarget: Pair<Double, Double>? = null
        private set
    var status = ""
        private set

    fun observe(fix: Fix, now: Long) {
        if (
            reference.size < 2 ||
                now - fix.time !in -2000L..12000L ||
                fix.time <= (latest ?: Long.MIN_VALUE)
        )
            return
        if (latest != null && fix.time - latest!! > 12000) {
            observations = 0
            outside = false
        }
        latest = fix.time
        offCourseTarget = null
        if (!fix.valid || fix.accuracy !in 0.0..30.0) {
            observations = 0
            status = "定位信号弱"
            return
        }
        val k = cos(fix.lat * DEG)
        fun wrap(d: Double) =
            when {
                d > 180 -> d - 360
                d < -180 -> d + 360
                else -> d
            }
        var nearest = Double.POSITIVE_INFINITY
        var targetLat = 0.0
        var targetLon = 0.0
        for (i in 1 until reference.size) {
            val p = reference[i - 1]
            val q = reference[i]
            if (p.segment != q.segment) continue
            val dx = wrap(q.fix.lon - p.fix.lon) * k
            val dy = q.fix.lat - p.fix.lat
            val a = wrap(fix.lon - p.fix.lon) * k
            val b = fix.lat - p.fix.lat
            val length = dx * dx + dy * dy
            val t = if (length == 0.0) 0.0 else ((a * dx + b * dy) / length).coerceIn(0.0, 1.0)
            val d = (a - dx * t).pow(2) + (b - dy * t).pow(2)
            if (d < nearest) {
                nearest = d
                targetLat = p.fix.lat + dy * t
                targetLon = wrap(p.fix.lon + wrap(q.fix.lon - p.fix.lon) * t)
            }
        }
        if (!nearest.isFinite()) return
        val meters = sqrt(nearest) * RADIUS * DEG
        if (!arrived && meters > 35) {
            status = "距线路 ${meters.roundToInt()} 米"
            return
        }
        arrived = true
        if (if (outside) meters <= 35 else meters - fix.accuracy >= 50) {
            if (observations++ == 0) first = fix.time
            if (
                if (outside) observations >= 2 && fix.time - first >= 4000
                else observations >= 3 && fix.time - first >= 8000
            ) {
                outside = !outside
                observations = 0
            }
        } else observations = 0
        if (outside) offCourseTarget = targetLat to targetLon
        status = if (outside) "已偏离线路 ${(meters/5).roundToInt()*5} 米" else "在线路上"
    }
}
