package cn.zhaodk.hiking.recording

import android.content.Context
import androidx.work.*
import java.io.File
import java.util.UUID
import java.util.concurrent.TimeUnit
import org.json.JSONObject

/** Only opt-in runs create this private, bounded file. It is never part of an activity upload. */
internal class RecordingDiagnostics
private constructor(private val path: File, private val created: Long) {
    companion object {
        private const val AGE = 24 * 60 * 60 * 1000L
        private const val CAP = 20 * 1024 * 1024L

        private fun file(context: Context, id: String) =
            File(File(context.noBackupFilesDir, "fix-diagnostics"), "${UUID.fromString(id)}.jsonl")

        fun clear(context: Context, id: String) {
            runCatching { file(context, id).delete() }
        }

        fun begin(context: Context, id: String): RecordingDiagnostics? =
            runCatching {
                    val path = file(context, id)
                    path.parentFile?.mkdirs()
                    val time = System.currentTimeMillis()
                    path.writeText(time.toString() + "\n")
                    val work =
                        OneTimeWorkRequestBuilder<DiagnosticsCleanup>()
                            .setInitialDelay(24, TimeUnit.HOURS)
                            .setInputData(workDataOf("activity" to id))
                            .build()
                    WorkManager.getInstance(context)
                        .enqueueUniqueWork("prune.fix.$id", ExistingWorkPolicy.REPLACE, work)
                    RecordingDiagnostics(path, time)
                }
                .getOrNull()

        fun summary(context: Context, id: String): Pair<Int, Int>? =
            runCatching {
                    val path = file(context, id)
                    if (!path.isFile) return null
                    path.bufferedReader().use { reader ->
                        val created = reader.readLine().toLong()
                        if (System.currentTimeMillis() - created >= AGE) {
                            path.delete()
                            return null
                        }
                        var fixes = 0
                        var accepted = 0
                        reader.forEachLine {
                            fixes++
                            accepted += JSONObject(it).optInt("accepted")
                        }
                        fixes to accepted
                    }
                }
                .getOrNull()
    }

    fun record(fix: Fix, moving: Boolean?, added: Int, received: Long) {
        if (!path.exists()) return
        if (received - created >= AGE) {
            path.delete()
            return
        }
        runCatching {
            val line =
                JSONObject()
                    .put("time", fix.time)
                    .put("received", received)
                    .put("lat", fix.lat)
                    .put("lon", fix.lon)
                    .put("accuracy", fix.accuracy)
                    .put("altitude", fix.height)
                    .put("speed", fix.speed)
                    .put("moving", moving)
                    .put("accepted", added)
                    .toString() + "\n"
            if (path.length() + line.length < CAP && path.usableSpace > 32 * 1024 * 1024)
                path.appendText(line)
        }
    }
}

class DiagnosticsCleanup(context: Context, parameters: WorkerParameters) :
    Worker(context, parameters) {
    override fun doWork(): Result {
        inputData.getString("activity")?.let { RecordingDiagnostics.clear(applicationContext, it) }
        return Result.success()
    }
}
