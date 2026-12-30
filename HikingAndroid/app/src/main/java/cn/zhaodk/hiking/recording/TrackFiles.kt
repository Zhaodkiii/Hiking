package cn.zhaodk.hiking.recording

import android.util.JsonReader
import android.util.JsonToken
import android.util.Xml
import java.io.*
import java.time.Instant
import java.util.zip.GZIPInputStream
import java.util.zip.GZIPOutputStream
import java.util.zip.ZipInputStream
import org.json.JSONObject
import org.xmlpull.v1.XmlPullParser

internal object TrackFiles {
    private const val MAX_POINTS = 500_000
    private const val MAX_PARTS = 4096
    private const val MAX_BYTES = 192L * 1024 * 1024

    private class Bounded(source: InputStream) : FilterInputStream(source) {
        private var readBytes = 0L

        private fun count(size: Int) {
            if (size <= 0) return
            readBytes += size
            require(readBytes <= MAX_BYTES) { "解压后文件过大" }
        }

        override fun read(): Int = super.read().also { if (it >= 0) count(1) }

        override fun read(b: ByteArray, off: Int, len: Int) = super.read(b, off, len).also(::count)
    }

    /** Compatible with HikingTrackStore+OSS.swift. The GPX export is a separate format. */
    fun gzip(hike: Hike, destination: File) {
        require(hike.points.size in 1..MAX_POINTS) { "轨迹点数量超限或没有轨迹" }
        val imported = hike.imported || hike.points.any { it.reason == "imported" }
        val source = if (imported) "gpx_import" else "phone_gps"
        GZIPOutputStream(destination.outputStream().buffered()).bufferedWriter().use { out ->
            val header =
                JSONObject()
                    .put("schema_version", 1)
                    .put("activity_id", hike.id)
                    .put("revision", 1)
                    .put("source", source)
                    .put("coordinate_system", "WGS84")
            out.write(header.toString().dropLast(1) + ",\"segments\":[")
            var last = -1
            var seq = 0
            var previousTime = 0L
            val ids = mutableSetOf<Int>()
            for ((segment, fix, reason) in hike.points) {
                if (segment != last) {
                    if (last != -1) out.write("]},")
                    require(ids.add(segment) && ids.size <= MAX_PARTS)
                    last = segment
                    seq = 0
                    previousTime = 0
                    val part =
                        JSONObject().put("id", "segment-$segment").put("start_reason", reason)
                    out.write(part.toString().dropLast(1) + ",\"points\":[")
                }
                require(fix.valid)
                if (seq > 0) out.write(",")
                val point =
                    JSONObject()
                        .put("seq", seq++)
                        .put("lon", fix.lon)
                        .put("lat", fix.lat)
                        .put("altitude_m", fix.height)
                        .put("horizontal_accuracy_m", fix.accuracy.takeIf { it >= 0 })
                        .put("vertical_accuracy_m", fix.verticalAccuracy)
                        .put("speed_mps", fix.speed)
                        .put("speed_accuracy_mps", fix.speedAccuracy)
                        .put("course_deg", fix.course)
                        .put("course_accuracy_deg", fix.courseAccuracy)
                if (fix.time > 0) {
                    require(fix.time >= previousTime)
                    previousTime = fix.time
                    point.put("time", fix.time.stamp())
                } else require(imported)
                out.write(point.toString())
            }
            out.write("]}]}")
        }
    }

    fun restore(input: InputStream, activityId: String? = null): List<TrackPoint> {
        val result = mutableListOf<TrackPoint>()
        JsonReader(Bounded(GZIPInputStream(input.buffered())).bufferedReader()).use { reader ->
            var schema = 0
            var id = ""
            var coordinateSystem = "WGS84"
            var segment = 0
            reader.beginObject()
            while (reader.hasNext()) {
                when (reader.nextName()) {
                    "schema_version" -> schema = reader.nextInt()
                    "activity_id" -> id = reader.nextString()
                    "coordinate_system" -> coordinateSystem = reader.nextString()
                    "segments" -> {
                        reader.beginArray()
                        while (reader.hasNext()) {
                            require(segment < MAX_PARTS)
                            reader.beginObject()
                            var reason = "legacy_unknown"
                            val start = result.size
                            while (reader.hasNext()) {
                                when (reader.nextName()) {
                                    "start_reason" -> reason = reader.nextString()
                                    "points" -> {
                                        reader.beginArray()
                                        while (reader.hasNext()) {
                                            require(result.size < MAX_POINTS)
                                            result += TrackPoint(segment, reader.fix(), reason)
                                        }
                                        reader.endArray()
                                    }
                                    else -> reader.skipValue()
                                }
                            }
                            reader.endObject()
                            if (start < result.size && result[start].reason != reason)
                                for (i in start until result.size) result[i] =
                                    result[i].copy(reason = reason)
                            segment++
                        }
                        reader.endArray()
                    }
                    else -> reader.skipValue()
                }
            }
            reader.endObject()
            require(reader.peek() == JsonToken.END_DOCUMENT)
            require(schema == 1 && coordinateSystem.equals("WGS84", true) && result.isNotEmpty())
            require(activityId == null || activityId.equals(id, true)) { "轨迹与活动标识不一致" }
        }
        return result
    }

    private fun JsonReader.fix(): Fix {
        var lat = Double.NaN
        var lon = Double.NaN
        var stamp = 0L
        var accuracy = -1.0
        var height: Double? = null
        var vacc: Double? = null
        var speed: Double? = null
        var sacc: Double? = null
        var course: Double? = null
        var cacc: Double? = null
        beginObject()
        while (hasNext()) {
            val field = nextName()
            if (peek() == JsonToken.NULL) {
                nextNull()
                continue
            }
            when (field) {
                "time" -> stamp = Instant.parse(nextString()).toEpochMilli()
                "lat" -> lat = nextDouble()
                "lon" -> lon = nextDouble()
                "altitude_m" -> height = nextDouble()
                "horizontal_accuracy_m" -> accuracy = nextDouble()
                "vertical_accuracy_m" -> vacc = nextDouble()
                "speed_mps" -> speed = nextDouble()
                "speed_accuracy_mps" -> sacc = nextDouble()
                "course_deg" -> course = nextDouble()
                "course_accuracy_deg" -> cacc = nextDouble()
                else -> skipValue()
            }
        }
        endObject()
        return Fix(lat, lon, stamp, accuracy, height, vacc, speed, sacc, course, cacc).also {
            require(it.valid)
        }
    }

    fun exportGpx(hike: Hike, output: OutputStream) {
        output.buffered().use { stream ->
            val xml = Xml.newSerializer()
            xml.setOutput(stream, "UTF-8")
            xml.startDocument("UTF-8", true)
            fun text(tag: String, value: String) {
                xml.startTag(null, tag).text(value).endTag(null, tag)
            }
            xml.startTag(null, "gpx")
                .attribute(null, "version", "1.1")
                .attribute(null, "creator", "OnTrail")
                .attribute(null, "xmlns", "http://www.topografix.com/GPX/1/1")
            for (mark in hike.marks) {
                if (mark.lat == null || mark.lon == null) continue
                xml.startTag(null, "wpt")
                    .attribute(null, "lat", mark.lat.toString())
                    .attribute(null, "lon", mark.lon.toString())
                if (mark.time > 0) text("time", mark.time.stamp())
                text("name", mark.title)
                if (mark.note.isNotEmpty()) text("desc", mark.note)
                xml.endTag(null, "wpt")
            }
            if (hike.points.isNotEmpty()) {
                xml.startTag(null, "trk")
                text("name", hike.activity)
                var last = -1
                for ((segment, p) in hike.points) {
                    if (last != segment) {
                        if (last >= 0) xml.endTag(null, "trkseg")
                        xml.startTag(null, "trkseg")
                        last = segment
                    }
                    xml.startTag(null, "trkpt")
                        .attribute(null, "lat", p.lat.toString())
                        .attribute(null, "lon", p.lon.toString())
                    p.height?.let { text("ele", it.toString()) }
                    if (p.time > 0) text("time", p.time.stamp())
                    xml.endTag(null, "trkpt")
                }
                xml.endTag(null, "trkseg")
                xml.endTag(null, "trk")
            }
            xml.endTag(null, "gpx")
            xml.endDocument()
            xml.flush()
        }
    }

    fun importRoute(input: InputStream, owner: String, name: String): Hike {
        val stream = input.buffered()
        stream.mark(4)
        val zipped = stream.read() == 80 && stream.read() == 75
        stream.reset()
        return if (zipped)
            ZipInputStream(stream).use { zip ->
                var index = 0
                while (true) {
                    val entry = zip.nextEntry ?: error("KMZ 中未找到线路文件")
                    if (!entry.isDirectory && entry.name.endsWith(".kml", true)) break
                    require(++index <= 256)
                    Bounded(zip)
                        .copyTo(
                            object : OutputStream() {
                                override fun write(b: Int) = Unit

                                override fun write(b: ByteArray, off: Int, len: Int) = Unit
                            }
                        )
                }
                parseXml(Bounded(zip), owner, name)
            }
        else stream.use { parseXml(Bounded(it), owner, name) }
    }

    private fun parseXml(input: InputStream, owner: String, name: String): Hike {
        val reader = Xml.newPullParser()
        reader.setFeature(XmlPullParser.FEATURE_PROCESS_DOCDECL, false)
        reader.setInput(input, null)
        val track = mutableListOf<TrackPoint>()
        val marks = mutableListOf<Mark>()
        val metrics = TrackMetrics()
        var segment = 0
        var title = ""
        var detail = ""
        var pointName = ""
        var inPoint = false
        var line = false
        fun add(fix: Fix) {
            require(track.size < MAX_POINTS && segment <= MAX_PARTS && fix.valid)
            if (
                fix.time > 0 &&
                    track.lastOrNull()?.let { it.segment == segment && it.fix.time > fix.time } ==
                        true
            )
                segment++
            val point = TrackPoint(segment, fix, "imported")
            metrics.add(point)
            track += point
        }
        fun mark(fix: Fix) {
            require(fix.valid && marks.size < 5000)
            marks +=
                Mark(
                    title = pointName.ifBlank { "标记 ${marks.size+1}" },
                    note = detail,
                    time = fix.time,
                    lat = fix.lat,
                    lon = fix.lon,
                )
        }
        while (reader.eventType != XmlPullParser.END_DOCUMENT) {
            if (reader.eventType == XmlPullParser.START_TAG) {
                val kind = reader.name
                when (kind) {
                    "trkseg",
                    "rte" -> segment++
                    "LineString",
                    "Track" -> {
                        segment++
                        line = true
                    }
                    "Point" -> inPoint = true
                    "Placemark" -> {
                        pointName = ""
                        detail = ""
                    }
                    "name" -> {
                        pointName = reader.nextText().take(120)
                        if (title.isBlank()) title = pointName
                    }
                    "description" -> detail = reader.nextText().take(4096)
                    "wpt",
                    "trkpt",
                    "rtept" -> {
                        val lat = reader.getAttributeValue(null, "lat").toDouble()
                        val lon = reader.getAttributeValue(null, "lon").toDouble()
                        var height: Double? = null
                        var time = 0L
                        pointName = ""
                        detail = ""
                        while (reader.next() != XmlPullParser.END_DOCUMENT) {
                            if (reader.eventType == XmlPullParser.END_TAG && reader.name == kind)
                                break
                            if (reader.eventType != XmlPullParser.START_TAG) continue
                            when (reader.name) {
                                "ele" ->
                                    height =
                                        reader.nextText().toDoubleOrNull()?.takeIf { it.isFinite() }
                                "name" -> pointName = reader.nextText().take(120)
                                "desc" -> detail = reader.nextText().take(4096)
                                "time" -> {
                                    val text = reader.nextText()
                                    time =
                                        runCatching { Instant.parse(text).toEpochMilli() }
                                            .getOrDefault(0L)
                                }
                            }
                        }
                        val fix = Fix(lat, lon, time, -1.0, height, height?.let { 0.0 })
                        if (kind == "wpt") mark(fix) else add(fix)
                    }
                    "coordinates",
                    "coord" -> {
                        val coordinates = reader.nextText().trim()
                        if (inPoint || line) {
                            val tokens =
                                if (kind == "coord")
                                    sequenceOf(coordinates.replace(Regex("\\s+"), ","))
                                else coordinates.splitToSequence(Regex("\\s+"))
                            for (token in tokens) {
                                val values = token.split(',')
                                if (values.size < 2) continue
                                val h =
                                    values.getOrNull(2)?.toDoubleOrNull()?.takeIf { it.isFinite() }
                                val fix =
                                    Fix(
                                        values[1].toDouble(),
                                        values[0].toDouble(),
                                        0,
                                        -1.0,
                                        h,
                                        h?.let { 0.0 },
                                    )
                                if (inPoint) mark(fix) else add(fix)
                            }
                        }
                    }
                }
            } else if (reader.eventType == XmlPullParser.END_TAG) {
                when (reader.name) {
                    "LineString",
                    "Track" -> line = false
                    "Point" -> inPoint = false
                }
            }
            reader.next()
        }
        require(track.size >= 2 || marks.isNotEmpty()) { "没有可用的线路或标记" }
        val start = track.firstOrNull { it.fix.time > 0 }?.fix?.time ?: System.currentTimeMillis()
        val end = maxOf(start, track.lastOrNull { it.fix.time > 0 }?.fix?.time ?: start)
        return Hike(
            owner = owner,
            activity = title.ifBlank { name.take(120) },
            start = start,
            end = end,
            activeMs = end - start,
            totals = metrics.totals,
            points = track,
            marks = marks,
            imported = true,
            checkpoint = end,
        )
    }
}
