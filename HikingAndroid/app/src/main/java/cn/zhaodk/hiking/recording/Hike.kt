package cn.zhaodk.hiking.recording

import cn.zhaodk.hiking.explore.SegmentedTrack
import java.time.Instant
import java.util.Locale
import java.util.UUID

internal data class ShotCapture(
    val time: Long,
    val segment: Int? = null,
    val offsetMm: Long? = null,
)

internal data class Mark(
    val id: String = UUID.randomUUID().toString(),
    val title: String,
    val note: String = "",
    val category: String = "other",
    val time: Long = System.currentTimeMillis(),
    val lat: Double? = null,
    val lon: Double? = null,
    val photos: List<String> = emptyList(), // app-private, absolute paths
    val segment: Int? = null,
    val offsetMm: Long? = null,
    val captures: List<ShotCapture> = emptyList(),
) {
    // Old drafts stored the first position on the waypoint itself.
    fun capture(index: Int) = captures.getOrNull(index) ?: ShotCapture(time, segment, offsetMm)
}

internal data class Hike(
    val id: String = UUID.randomUUID().toString(),
    val owner: String, // empty for local guest
    val activity: String = "徒步",
    val start: Long = System.currentTimeMillis(),
    val end: Long? = null,
    val activeMs: Long = 0,
    val totals: Totals = Totals(),
    val points: List<TrackPoint> = emptyList(),
    val marks: List<Mark> = emptyList(),
    val reference: List<TrackPoint> = emptyList(),
    val imported: Boolean = false,
    val checkpoint: Long = start,
    val pauseReason: String? = null,
    val planId: String? = null,
    val review: String? = null,
    val referenceInfo: ReferenceInfo = ReferenceInfo(),
) {
    val referenceVersionId
        get() = referenceInfo.versionId

    val referenceTitle
        get() = referenceInfo.title

    val referenceWaypoints
        get() = referenceInfo.waypoints

    val complete
        get() = end != null

    val km
        get() = String.format(Locale.ROOT, "%.2f", totals.meters / 1000)

    val elapsedMs
        get() = (end ?: checkpoint) - start
}

internal fun clockString(millis: Long): String {
    val sec = millis.coerceAtLeast(0) / 1000
    return if (sec >= 3600)
        String.format(Locale.ROOT, "%d:%02d:%02d", sec / 3600, sec / 60 % 60, sec % 60)
    else String.format(Locale.ROOT, "%02d:%02d", sec / 60, sec % 60)
}

internal fun Fix.pair() = lat to lon

internal fun List<TrackPoint>.lines() =
    groupBy { it.segment }.values.map { line -> line.map { it.fix.pair() } }

internal fun List<Pair<Double, Double>>.asReference() =
    ((this as? SegmentedTrack)?.segments ?: listOf(this)).flatMapIndexed { index, line ->
        line.map { (lat, lon) -> TrackPoint(index, Fix(lat, lon, 0), "imported") }
    }

internal fun Long.stamp() = Instant.ofEpochMilli(this).toString()
