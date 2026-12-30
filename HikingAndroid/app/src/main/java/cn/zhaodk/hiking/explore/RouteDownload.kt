package cn.zhaodk.hiking.explore

import android.content.Context
import androidx.work.*
import cn.zhaodk.hiking.core.Api
import cn.zhaodk.hiking.core.ApiError
import java.io.IOException
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.map

internal const val DOWNLOAD_TAG = "cn.zhaodk.hiking.public.offline"

internal fun downloadName(version: String) = "$DOWNLOAD_TAG.${Api.baseUrl.hashCode()}.$version"

internal fun WorkManager.downloadState(version: String) =
    getWorkInfosForUniqueWorkFlow(downloadName(version)).map { rows ->
        rows.firstOrNull { !it.state.isFinished } ?: rows.firstOrNull()
    }

internal fun WorkManager.enqueueRoute(route: Route, unmetered: Boolean) {
    val request =
        OneTimeWorkRequestBuilder<RouteDownload>()
            .setInputData(
                workDataOf(
                    "version" to route.version,
                    "route" to route.id,
                    "number" to route.number,
                    "server" to Api.baseUrl,
                )
            )
            .setConstraints(
                Constraints.Builder()
                    .setRequiredNetworkType(
                        if (unmetered) NetworkType.UNMETERED else NetworkType.CONNECTED
                    )
                    .build()
            )
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
            .addTag(DOWNLOAD_TAG)
            .addTag(downloadName(route.version))
            .build()
    enqueueUniqueWork(downloadName(route.version), ExistingWorkPolicy.KEEP, request)
}

/**
 * Only public IDs are persisted. Signed grants and current visibility are refreshed on each
 * attempt.
 */
class RouteDownload(context: Context, parameters: WorkerParameters) :
    CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result {
        if (inputData.getString("server") != Api.baseUrl) return Result.failure()
        return try {
            val id = UUID.fromString(inputData.getString("version")).toString()
            val route = Route(Api.get("hiking/route-versions/$id/"))
            require(
                route.version == id &&
                    route.id == inputData.getString("route") &&
                    route.number == inputData.getInt("number", 0) &&
                    !route.json.optBoolean("demo")
            )
            var last = -1
            RouteStore(applicationContext).install(route) { value ->
                val percent = (value * 100).toInt()
                if (percent > last) {
                    last = percent
                    setProgressAsync(workDataOf("progress" to percent))
                }
            }
            Result.success()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            val temporary =
                if (e is ApiError) e.status in setOf(408, 429) || e.status >= 500
                else e is IOException
            if (temporary && runAttemptCount < 5) Result.retry() else Result.failure()
        }
    }
}
