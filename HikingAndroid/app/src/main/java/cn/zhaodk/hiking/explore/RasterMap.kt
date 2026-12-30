package cn.zhaodk.hiking.explore

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.graphics.BitmapFactory
import android.net.Uri
import java.io.File
import java.io.InputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import org.osmdroid.tileprovider.MapTileProviderArray
import org.osmdroid.tileprovider.modules.IArchiveFile
import org.osmdroid.tileprovider.modules.MapTileFileArchiveProvider
import org.osmdroid.tileprovider.tilesource.ITileSource
import org.osmdroid.tileprovider.tilesource.XYTileSource
import org.osmdroid.tileprovider.util.SimpleRegisterReceiver
import org.osmdroid.util.MapTileIndex

internal fun Context.rasterMap() = File(noBackupFilesDir, "trail.mbtiles")

internal fun referenceRaster(context: Context, versionId: String?): File? {
    if (versionId == null) return null
    return runCatching {
            val store = RouteStore(context)
            store.raster(versionId).takeIf { !store.revoked(versionId) && it.isFile }
        }
        .getOrNull()
}

internal suspend fun importRaster(
    context: Context,
    uri: Uri,
    target: File = context.rasterMap(),
    beforeCommit: () -> Unit = {},
) =
    withContext(Dispatchers.IO) {
        val temp = File.createTempFile("raster", ".partial", context.noBackupFilesDir)
        try {
            requireNotNull(context.contentResolver.openInputStream(uri)).use { input ->
                temp.outputStream().use { out ->
                    val buffer = ByteArray(256 * 1024)
                    while (true) {
                        ensureActive()
                        val size = input.read(buffer)
                        if (size < 0) break
                        require(temp.usableSpace > size + 1_000_000_000L) { "本机空间不足，无法保存这份离线底图。" }
                        out.write(buffer, 0, size)
                    }
                    out.fd.sync()
                }
            }
            val archive = RasterArchive()
            try {
                archive.init(temp)
            } finally {
                archive.close()
            }
            ensureActive()
            beforeCommit()
            Files.move(
                temp.toPath(),
                target.toPath(),
                StandardCopyOption.ATOMIC_MOVE,
                StandardCopyOption.REPLACE_EXISTING,
            )
        } finally {
            temp.delete()
        }
    }

private class RasterArchive : IArchiveFile {
    private var database: SQLiteDatabase? = null
    private var xyz = false
    lateinit var source: ITileSource
    lateinit var zooms: IntRange
    var edge = 0

    override fun init(file: File) {
        val db = SQLiteDatabase.openDatabase(file.path, null, SQLiteDatabase.OPEN_READONLY)
        database = db
        if (
            db.rawQuery("SELECT 1 FROM sqlite_master WHERE name='metadata'", null).use {
                it.moveToFirst()
            }
        ) {
            db.rawQuery(
                    "SELECT DISTINCT lower(trim(value)) FROM metadata WHERE lower(name)='scheme'",
                    null,
                )
                .use {
                    if (it.moveToFirst()) {
                        require(it.count == 1 && it.getString(0) in setOf("xyz", "tms"))
                        xyz = it.getString(0) == "xyz"
                    }
                }
        }
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        db.rawQuery(
                "SELECT tile_data FROM tiles WHERE length(tile_data) BETWEEN 1 AND 2097152 LIMIT 1",
                null,
            )
            .use {
                require(it.moveToFirst())
                val bytes = it.getBlob(0)
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
                require(options.outMimeType in setOf("image/png", "image/jpeg"))
                require(
                    options.outWidth in setOf(256, 512) && options.outWidth == options.outHeight
                )
            }
        db.rawQuery("SELECT min(zoom_level), max(zoom_level) FROM tiles", null).use {
            require(it.moveToFirst())
            val lo = it.getInt(0)
            val hi = it.getInt(1)
            require(lo in 0..22 && hi in lo..22)
            zooms = lo..hi
            edge = options.outWidth
            source = XYTileSource("TrailOffline", lo, hi, options.outWidth, ".png", emptyArray())
        }
    }

    @Synchronized
    override fun getInputStream(tileSource: ITileSource, index: Long): InputStream? {
        val z = MapTileIndex.getZoom(index)
        val x = MapTileIndex.getX(index)
        val row = tileRow(z, MapTileIndex.getY(index), xyz)
        return database
            ?.rawQuery(
                "SELECT tile_data FROM tiles WHERE zoom_level=? AND tile_column=? AND tile_row=? AND length(tile_data)<=2097152 LIMIT 1",
                arrayOf(z.toString(), x.toString(), row.toString()),
            )
            ?.use { if (it.moveToFirst()) it.getBlob(0).inputStream() else null }
    }

    @Synchronized
    override fun close() {
        database?.close()
        database = null
    }

    override fun getTileSources(): Set<String> = emptySet()

    override fun setIgnoreTileSource(ignore: Boolean) = Unit
}

internal suspend fun offlineProvider(context: Context, file: File): MapTileProviderArray {
    val raster = RasterArchive()
    return try {
        withContext(Dispatchers.IO) { raster.init(file) }
        val receiver = SimpleRegisterReceiver(context)
        val provider = MapTileFileArchiveProvider(receiver, raster.source, arrayOf(raster), true)
        MapTileProviderArray(raster.source, receiver, arrayOf(provider)).apply {
            setUseDataConnection(false)
        }
    } catch (error: Throwable) {
        raster.close()
        throw error
    }
}

internal suspend fun rasterCoverage(file: File, lines: List<List<LatLon>>): TileCoverage =
    withContext(Dispatchers.IO) {
        val raster = RasterArchive()
        try {
            raster.init(file)
            tileCoverage(lines, raster.zooms) { z, x, y ->
                ensureActive()
                val bytes =
                    raster.getInputStream(raster.source, MapTileIndex.getTileIndex(z, x, y))?.use {
                        it.readBytes()
                    } ?: return@tileCoverage false
                val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
                if (
                    options.outWidth != raster.edge ||
                        options.outHeight != raster.edge ||
                        options.outMimeType !in setOf("image/png", "image/jpeg")
                )
                    return@tileCoverage false
                val tile =
                    BitmapFactory.decodeByteArray(bytes, 0, bytes.size) ?: return@tileCoverage false
                tile.recycle()
                true
            }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: Exception) {
            TileCoverage.Unknown
        } finally {
            raster.close()
        }
    }
