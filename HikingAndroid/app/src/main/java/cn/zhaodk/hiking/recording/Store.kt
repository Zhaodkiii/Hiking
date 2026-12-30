package cn.zhaodk.hiking.recording

import android.content.ContentValues
import android.content.Context
import android.database.Cursor
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import java.io.File
import kotlinx.coroutines.flow.MutableStateFlow
import org.json.JSONArray
import org.json.JSONObject

/** A checkpoint and its surviving fixes are one commit. Evictable caches never hold drafts. */
internal class Store private constructor(private val app: android.app.Application) :
    SQLiteOpenHelper(
        app,
        "hiking-records-" +
            java.util.UUID.nameUUIDFromBytes(cn.zhaodk.hiking.BuildConfig.API_ROOT.toByteArray()) +
            ".db",
        null,
        2,
    ) {
    companion object {
        @Volatile private var instance: Store? = null

        fun get(context: Context): Store =
            instance
                ?: synchronized(this) {
                    instance
                        ?: Store(context.applicationContext as android.app.Application).also {
                            instance = it
                        }
                }
    }

    val historyRevision = MutableStateFlow(0L)

    override fun onConfigure(db: SQLiteDatabase) {
        db.setForeignKeyConstraintsEnabled(true)
    }

    private fun createGuide(db: SQLiteDatabase) {
        db.execSQL(
            "CREATE TABLE IF NOT EXISTS guide (hike TEXT PRIMARY KEY REFERENCES hike(id) ON DELETE CASCADE,payload TEXT NOT NULL)"
        )
    }

    private fun SQLiteDatabase.writeGuide(hike: Hike) {
        delete("guide", "hike=?", arrayOf(hike.id))
        if (hike.reference.isNotEmpty())
            execSQL("INSERT INTO guide VALUES(?,?)", arrayOf(hike.id, hike.referenceInfo.encoded()))
    }

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            """CREATE TABLE hike(id TEXT PRIMARY KEY, owner TEXT NOT NULL, activity TEXT NOT NULL,
            start INTEGER NOT NULL, end_ms INTEGER, active INTEGER NOT NULL, checkpoint INTEGER NOT NULL,
            reason TEXT, imported INTEGER NOT NULL, meters REAL NOT NULL, ascent REAL NOT NULL,
            descent REAL NOT NULL, moving REAL NOT NULL, elevation INTEGER NOT NULL, planid TEXT, review TEXT)"""
        )
        createGuide(db)
        db.execSQL("CREATE INDEX history ON hike(owner,start DESC)")
        db.execSQL("CREATE UNIQUE INDEX single_draft ON hike(owner) WHERE end_ms IS NULL")
        db.execSQL(
            """CREATE TABLE fix(hike TEXT REFERENCES hike(id) ON DELETE CASCADE, ref INTEGER NOT NULL,
            idx INTEGER NOT NULL, segment INTEGER NOT NULL, reason TEXT NOT NULL, lat REAL NOT NULL,
            lon REAL NOT NULL, stamp INTEGER NOT NULL, accuracy REAL NOT NULL, height REAL,
            vacc REAL, speed REAL, sacc REAL, course REAL, cacc REAL, PRIMARY KEY(hike,ref,idx))"""
        )
        db.execSQL(
            """CREATE TABLE marker(hike TEXT REFERENCES hike(id) ON DELETE CASCADE,
            id TEXT NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(hike,id))"""
        )
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        if (oldVersion == 1 && newVersion == 2) createGuide(db)
        else error("Missing hike upgrade from $oldVersion to $newVersion")
    }

    private fun Hike.values() =
        ContentValues().apply {
            put("id", id)
            put("owner", owner)
            put("activity", activity)
            put("start", start)
            put("end_ms", end)
            put("active", activeMs)
            put("checkpoint", checkpoint)
            put("reason", pauseReason)
            put("imported", imported)
            put("meters", totals.meters)
            put("ascent", totals.ascent)
            put("descent", totals.descent)
            put("moving", totals.moving)
            put("elevation", totals.hasElevation)
            put("planid", planId)
            put("review", review)
        }

    private fun Cursor.header() =
        Hike(
            id = getString(0),
            owner = getString(1),
            activity = getString(2),
            start = getLong(3),
            end = if (isNull(4)) null else getLong(4),
            activeMs = getLong(5),
            checkpoint = getLong(6),
            pauseReason = getString(7),
            imported = getInt(8) != 0,
            totals =
                Totals(getDouble(9), getDouble(10), getDouble(11), getDouble(12), getInt(13) != 0),
            planId = getString(14),
            review = getString(15),
        )

    private fun SQLiteDatabase.batch(block: SQLiteDatabase.() -> Unit) {
        beginTransaction()
        try {
            block()
            setTransactionSuccessful()
        } finally {
            endTransaction()
        }
    }

    private fun SQLiteDatabase.append(id: String, ref: Int, offset: Int, points: List<TrackPoint>) {
        if (points.isEmpty()) return
        compileStatement("INSERT INTO fix VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)").use { sql ->
            fun optional(index: Int, value: Double?) {
                if (value == null) sql.bindNull(index) else sql.bindDouble(index, value)
            }
            sql.bindString(1, id)
            sql.bindLong(2, ref.toLong())
            points.forEachIndexed { i, p ->
                sql.bindLong(3, (offset + i).toLong())
                sql.bindLong(4, p.segment.toLong())
                sql.bindString(5, p.reason)
                val f = p.fix
                sql.bindDouble(6, f.lat)
                sql.bindDouble(7, f.lon)
                sql.bindLong(8, f.time)
                sql.bindDouble(9, f.accuracy)
                optional(10, f.height)
                optional(11, f.verticalAccuracy)
                optional(12, f.speed)
                optional(13, f.speedAccuracy)
                optional(14, f.course)
                optional(15, f.courseAccuracy)
                sql.executeInsert()
            }
        }
    }

    private fun SQLiteDatabase.markers(hike: Hike) {
        delete("marker", "hike=?", arrayOf(hike.id))
        for (mark in hike.marks) {
            val json =
                JSONObject()
                    .put("name", mark.title)
                    .put("note", mark.note)
                    .put("category", mark.category)
                    .put("time", mark.time)
                    .put("lat", mark.lat)
                    .put("lon", mark.lon)
                    .put("photos", JSONArray(mark.photos))
                    .put("segment", mark.segment)
                    .put("offset", mark.offsetMm)
                    .put(
                        "captures",
                        JSONArray().apply {
                            mark.captures.forEach { shot ->
                                put(
                                    JSONObject()
                                        .put("time", shot.time)
                                        .put("segment", shot.segment)
                                        .put("offset", shot.offsetMm)
                                )
                            }
                        },
                    )
            execSQL("INSERT INTO marker VALUES(?,?,?)", arrayOf(hike.id, mark.id, json.toString()))
        }
    }

    /** New recording/import/restore. Never overwrite another user or a live draft. */
    @Synchronized
    fun save(hike: Hike) {
        writableDatabase.batch {
            val existing =
                rawQuery("SELECT owner,end_ms FROM hike WHERE id=?", arrayOf(hike.id)).use {
                    if (it.moveToFirst()) {
                        require(it.getString(0) == hike.owner && !it.isNull(1) && hike.complete) {
                            "本机已有进行中的活动"
                        }
                        true
                    } else false
                }
            if (existing) delete("hike", "id=?", arrayOf(hike.id))
            insertOrThrow("hike", null, hike.values())
            append(hike.id, 0, 0, hike.points)
            append(hike.id, 1, 0, hike.reference)
            writeGuide(hike)
            markers(hike)
        }
        historyRevision.value++
    }

    @Synchronized
    fun commit(
        hike: Hike,
        added: List<TrackPoint> = emptyList(),
        marksChanged: Boolean = false,
        routeChanged: Boolean = false,
    ) {
        writableDatabase.batch {
            check(
                update(
                    "hike",
                    hike.values(),
                    "id=? AND owner=? AND end_ms IS NULL",
                    arrayOf(hike.id, hike.owner),
                ) == 1
            ) {
                "记录已结束"
            }
            append(hike.id, 0, hike.points.size - added.size, added)
            if (marksChanged) markers(hike)
            if (routeChanged) {
                delete("fix", "hike=? AND ref=1", arrayOf(hike.id))
                append(hike.id, 1, 0, hike.reference)
                writeGuide(hike)
            }
        }
        if (hike.complete) {
            historyRevision.value++
            runCatching { app.enqueueBackup(hike, true) }
        }
    }

    @Synchronized
    fun updateDetails(hike: Hike) {
        require(hike.complete)
        val changes =
            ContentValues().apply {
                put("activity", hike.activity)
                put("review", hike.review)
            }
        writableDatabase.batch {
            check(
                update(
                    "hike",
                    changes,
                    "id=? AND owner=? AND end_ms IS NOT NULL",
                    arrayOf(hike.id, hike.owner),
                ) == 1
            )
            markers(hike)
        }
        historyRevision.value++
        runCatching { app.enqueueBackup(hike, true) }
    }

    @Synchronized
    fun list(owner: String): List<Hike> =
        readableDatabase
            .rawQuery(
                "SELECT * FROM hike WHERE owner=? AND end_ms IS NOT NULL ORDER BY start DESC",
                arrayOf(owner),
            )
            .use { rows -> buildList { while (rows.moveToNext()) add(rows.header()) } }

    /** Small gallery geometry. Keep each part's two endpoints and never load attachments here. */
    fun thumbnail(id: String, owner: String, samples: Int = 512): List<List<Pair<Double, Double>>> {
        val sql =
            """SELECT f.segment, f.lat, f.lon FROM fix f JOIN hike h ON f.hike=h.id
            WHERE f.hike=? AND h.owner=? AND h.end_ms IS NOT NULL AND f.ref=0 ORDER BY f.idx"""
        return readableDatabase.rawQuery(sql, arrayOf(id, owner)).use { rows ->
            val stride = (rows.count / samples.coerceAtLeast(1)).coerceAtLeast(1)
            val parts = mutableListOf<MutableList<Pair<Double, Double>>>()
            var previous: Int? = null
            var lat = 0.0
            var lon = 0.0
            var skipped = false
            fun finish() {
                if (skipped) parts.last().add(lat to lon)
            }
            while (rows.moveToNext()) {
                val segment = rows.getInt(0)
                val nextLon = rows.getDouble(2)
                val newLine = previous != segment || kotlin.math.abs(nextLon - lon) > 180.0
                if (newLine) {
                    finish()
                    parts.add(mutableListOf())
                }
                previous = segment
                lat = rows.getDouble(1)
                lon = nextLon
                skipped = !newLine && rows.position % stride != 0
                if (!skipped) parts.last().add(lat to lon)
            }
            finish()
            parts
        }
    }

    @Synchronized
    fun draft(owner: String): Hike? =
        readableDatabase
            .rawQuery("SELECT id FROM hike WHERE owner=? AND end_ms IS NULL", arrayOf(owner))
            .use { if (it.moveToFirst()) load(it.getString(0), owner) else null }

    @Synchronized
    fun load(id: String, owner: String): Hike? {
        val db = readableDatabase
        val header =
            db.rawQuery("SELECT * FROM hike WHERE owner=? AND id=?", arrayOf(owner, id)).use {
                if (it.moveToFirst()) it.header() else return null
            }
        fun points(ref: Int) =
            db.rawQuery(
                    "SELECT * FROM fix WHERE hike=? AND ref=? ORDER BY idx",
                    arrayOf(id, ref.toString()),
                )
                .use { c ->
                    fun optional(index: Int) = if (c.isNull(index)) null else c.getDouble(index)
                    buildList {
                        while (c.moveToNext()) add(
                            TrackPoint(
                                c.getInt(3),
                                Fix(
                                    c.getDouble(5),
                                    c.getDouble(6),
                                    c.getLong(7),
                                    c.getDouble(8),
                                    optional(9),
                                    optional(10),
                                    optional(11),
                                    optional(12),
                                    optional(13),
                                    optional(14),
                                ),
                                c.getString(4),
                            )
                        )
                    }
                }
        val marks =
            db.rawQuery("SELECT id,payload FROM marker WHERE hike=? ORDER BY rowid", arrayOf(id))
                .use { c ->
                    buildList {
                        while (c.moveToNext()) {
                            val obj = JSONObject(c.getString(1))
                            val photos = obj.getJSONArray("photos")
                            add(
                                Mark(
                                    c.getString(0),
                                    obj.getString("name"),
                                    obj.getString("note"),
                                    obj.getString("category"),
                                    obj.getLong("time"),
                                    obj.optDouble("lat").takeIf { it.isFinite() },
                                    obj.optDouble("lon").takeIf { it.isFinite() },
                                    List(photos.length()) { photos.getString(it) },
                                    obj.optInt("segment").takeIf { obj.has("segment") },
                                    obj.optLong("offset").takeIf { obj.has("offset") },
                                    obj.optJSONArray("captures")
                                        ?.let { array ->
                                            List(array.length()) { index ->
                                                val shot = array.getJSONObject(index)
                                                ShotCapture(
                                                    shot.getLong("time"),
                                                    shot.optInt("segment").takeIf {
                                                        shot.has("segment")
                                                    },
                                                    shot.optLong("offset").takeIf {
                                                        shot.has("offset")
                                                    },
                                                )
                                            }
                                        }
                                        .orEmpty(),
                                )
                            )
                        }
                    }
                }
        val guide =
            db.rawQuery("SELECT payload FROM guide WHERE hike=?", arrayOf(id)).use {
                if (it.moveToFirst())
                    runCatching { ReferenceInfo.decode(it.getString(0)) }.getOrNull()
                else null
            }
        return header.copy(
            points = points(0),
            reference = points(1),
            marks = marks,
            referenceInfo = guide ?: ReferenceInfo(),
        )
    }

    @Synchronized
    fun delete(id: String, owner: String, draft: Boolean = false) {
        val record = load(id, owner) ?: return
        require(record.complete != draft)
        check(writableDatabase.delete("hike", "id=? AND owner=?", arrayOf(id, owner)) == 1)
        RecordingDiagnostics.clear(app, id)
        cleanPhotos(record.marks.flatMap { it.photos })
        historyRevision.value++
    }

    fun cleanPhotos(paths: List<String>) {
        if (paths.isEmpty()) return
        val root = File(app.filesDir, "hiking-photos")
        paths.distinct().forEach { path ->
            runCatching {
                val file = File(path)
                if (file.canonicalFile.parentFile == root.canonicalFile) PhotoWork(file).delete()
            }
        }
    }
}
