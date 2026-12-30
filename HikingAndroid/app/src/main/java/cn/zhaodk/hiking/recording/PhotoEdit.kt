package cn.zhaodk.hiking.recording

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import java.io.File
import java.util.UUID
import kotlin.math.*
import org.json.JSONArray
import org.json.JSONObject

/**
 * Unit coordinates are relative to the image after all earlier transforms. A crop, turn or
 * reflection is an undoable operation too. Preview and export consume the same journal.
 */
internal enum class EditKind {
    Pen,
    Highlight,
    Arrow,
    Circle,
    Box,
    Pixelate,
    Text,
    Sticker,
    Crop,
    Rotate,
    Mirror,
}

internal data class UnitPoint(val x: Float, val y: Float)

internal data class BoxRegion(
    val left: Float,
    val top: Float,
    val right: Float,
    val bottom: Float,
) {
    val width
        get() = right - left

    val height
        get() = bottom - top

    fun pixels(width: Int, height: Int): IntArray {
        val x = (left * width).roundToInt().coerceIn(0, width - 1)
        val y = (top * height).roundToInt().coerceIn(0, height - 1)
        return intArrayOf(
            x,
            y,
            (right * width).roundToInt().coerceIn(x + 1, width),
            (bottom * height).roundToInt().coerceIn(y + 1, height),
        )
    }
}

internal data class PhotoEdit(
    val kind: EditKind,
    val points: List<UnitPoint> = emptyList(),
    val color: Int = 0xffff453a.toInt(),
    val width: Float = .008f,
    val text: String = "",
    val scale: Float = 1f,
    val degrees: Float = 0f,
    val style: Int = 0,
    val minutes: Int = 0,
) {
    fun region(): BoxRegion {
        val a = points.first()
        val b = points.last()
        return BoxRegion(min(a.x, b.x), min(a.y, b.y), max(a.x, b.x), max(a.y, b.y))
    }

    fun encoded(): JSONObject =
        JSONObject()
            .put("kind", kind.name)
            .put("color", color)
            .put("width", width.toDouble())
            .put("text", text)
            .put("scale", scale.toDouble())
            .put("degrees", degrees.toDouble())
            .put("style", style)
            .put("minutes", minutes)
            .put(
                "points",
                JSONArray().apply {
                    for ((x, y) in points) put(JSONArray().put(x.toDouble()).put(y.toDouble()))
                },
            )

    companion object {
        fun read(json: JSONObject): PhotoEdit {
            val kind = EditKind.valueOf(json.getString("kind"))
            val array = json.getJSONArray("points")
            require(array.length() <= 20_000)
            val vertices =
                List(array.length()) { index ->
                    val p = array.getJSONArray(index)
                    val x = p.getDouble(0).toFloat()
                    val y = p.getDouble(1).toFloat()
                    require(x in 0f..1f && y in 0f..1f)
                    UnitPoint(x, y)
                }
            require(vertices.isNotEmpty() || kind == EditKind.Rotate || kind == EditKind.Mirror)
            return PhotoEdit(
                kind,
                vertices,
                json.getInt("color"),
                json.getDouble("width").toFloat().coerceIn(.001f, .2f),
                json.optString("text").take(500),
                json.optDouble("scale", 1.0).toFloat().coerceIn(.25f, 4f),
                json.optDouble("degrees", 0.0).toFloat() % 360f,
                json.optInt("style").coerceIn(0, 4),
                json.optInt("minutes").coerceIn(0, 1439),
            )
        }
    }
}

internal fun PhotoEdit.paint(canvas: Canvas, w: Float, h: Float, deck: StickerDeck? = null) {
    if (points.isEmpty()) return
    val thickness = max(1f, min(w, h) * width)
    val brush =
        Paint(Paint.ANTI_ALIAS_FLAG).also {
            it.strokeCap = Paint.Cap.ROUND
            it.strokeJoin = Paint.Join.ROUND
            it.strokeWidth = thickness
            it.color = color
            it.style = Paint.Style.STROKE
        }
    val a = points.first()
    val b = points.last()
    val rect = region()
    val bounds = RectF(rect.left * w, rect.top * h, rect.right * w, rect.bottom * h)
    val x = b.x * w
    val y = b.y * h
    when (kind) {
        EditKind.Pen,
        EditKind.Highlight -> {
            if (kind == EditKind.Highlight) {
                brush.alpha = 105
                brush.strokeWidth *= 4
            }
            if (points.size == 1) canvas.drawPoint(x, y, brush)
            else {
                val stroke = Path()
                stroke.moveTo(a.x * w, a.y * h)
                points.drop(1).forEach { stroke.lineTo(it.x * w, it.y * h) }
                canvas.drawPath(stroke, brush)
            }
        }
        EditKind.Arrow -> {
            canvas.drawLine(a.x * w, a.y * h, x, y, brush)
            val angle = atan2(y - a.y * h, x - a.x * w)
            val head = min(hypot(y - a.y * h, x - a.x * w) * 0.48f, thickness * 5)
            for (arc in listOf(angle - .57f, angle + .57f)) canvas.drawLine(
                x,
                y,
                x - head * cos(arc),
                y - head * sin(arc),
                brush,
            )
        }
        EditKind.Circle -> canvas.drawOval(bounds, brush)
        EditKind.Box -> canvas.drawRect(bounds, brush)
        EditKind.Pixelate,
        EditKind.Crop -> {
            brush.style = Paint.Style.FILL
            brush.color = 0x66555555
            canvas.drawRect(bounds, brush)
            brush.style = Paint.Style.STROKE
            brush.strokeWidth = 2f
            brush.color = android.graphics.Color.WHITE
            canvas.drawRect(bounds, brush)
        }
        EditKind.Sticker -> paintSticker(canvas, w, h, deck)
        EditKind.Text -> {
            canvas.save()
            canvas.rotate(degrees, x, y)
            brush.typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
            brush.textAlign = Paint.Align.CENTER
            brush.textSize = min(w, h) * (width * 5 + .025f) * scale
            val length = brush.measureText(text)
            if (length > w * .96f) brush.textSize *= w * .96f / length
            val half = brush.measureText(text) / 2
            val mid = x.coerceIn(half, max(half, w - half))
            val yBase =
                (y - (brush.ascent() + brush.descent()) / 2).coerceIn(
                    -brush.ascent(),
                    max(-brush.ascent(), h - brush.descent()),
                )
            brush.color = android.graphics.Color.BLACK
            brush.strokeWidth = brush.textSize * .10f
            canvas.drawText(text, mid, yBase, brush)
            brush.style = Paint.Style.FILL
            brush.color = color
            canvas.drawText(text, mid, yBase, brush)
            canvas.restore()
        }
        else -> Unit
    }
}

/** Markup originals and layers stay in the local private directory, separate from upload files. */
internal class PhotoWork(val rendered: File, private val deck: StickerDeck? = null) {
    private val directory = File(rendered.parentFile, "markup/" + rendered.nameWithoutExtension)
    private val original = File(directory, "source")
    private val recipe = File(directory, "layers.json")
    val edited
        get() = original.isFile && recipe.isFile

    private val source
        get() = if (edited) original else rendered

    fun read(): List<PhotoEdit> {
        if (!edited) return emptyList()
        val manifest = JSONObject(recipe.readText())
        require(manifest.getInt("version") == 1)
        val layers = manifest.getJSONArray("layers")
        require(layers.length() <= 200)
        return List(layers.length()) { PhotoEdit.read(layers.getJSONObject(it)) }
    }

    fun render(edits: List<PhotoEdit>, preview: Boolean): Bitmap {
        val input = source.absolutePath
        val options =
            BitmapFactory.Options().apply {
                inSampleSize = 1
                inMutable = true
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
        if (preview) {
            val size = BitmapFactory.Options().also { it.inJustDecodeBounds = true }
            BitmapFactory.decodeFile(input, size)
            while (max(size.outWidth, size.outHeight) / options.inSampleSize > 1500) options
                .inSampleSize *= 2
        }
        var image = requireNotNull(BitmapFactory.decodeFile(input, options))
        for (layer in edits) {
            val w = image.width
            val h = image.height
            val next =
                when (layer.kind) {
                    EditKind.Crop -> {
                        val (l, t, r, b) = layer.region().pixels(w, h)
                        Bitmap.createBitmap(image, l, t, r - l, b - t)
                    }
                    EditKind.Mirror,
                    EditKind.Rotate -> {
                        val matrix = Matrix()
                        if (layer.kind == EditKind.Rotate) matrix.setRotate(90f)
                        else matrix.setScale(-1f, 1f)
                        Bitmap.createBitmap(image, 0, 0, w, h, matrix, true)
                    }
                    EditKind.Pixelate -> {
                        val (l, t, r, b) = layer.region().pixels(w, h)
                        val pixels = max(5, min(w, h) / 36)
                        val small =
                            Bitmap.createBitmap(
                                max(1, (r - l) / pixels),
                                max(1, (b - t) / pixels),
                                Bitmap.Config.ARGB_8888,
                            )
                        Canvas(small)
                            .drawBitmap(
                                image,
                                Rect(l, t, r, b),
                                Rect(0, 0, small.width, small.height),
                                Paint(Paint.FILTER_BITMAP_FLAG),
                            )
                        Canvas(image)
                            .drawBitmap(
                                small,
                                null,
                                Rect(l, t, r, b),
                                Paint().apply { isFilterBitmap = false },
                            )
                        small.recycle()
                        image
                    }
                    else -> {
                        layer.paint(Canvas(image), w.toFloat(), h.toFloat(), deck)
                        image
                    }
                }
            if (next !== image) image.recycle()
            image =
                if (next.isMutable) next
                else {
                    val mutable = requireNotNull(next.copy(Bitmap.Config.ARGB_8888, true))
                    next.recycle()
                    mutable
                }
        }
        return image
    }

    /**
     * A fresh UUID prevents stale image-cache hits. The accepted draft is never mutated on failure.
     */
    fun flatten(edits: List<PhotoEdit>): File {
        val file = File(rendered.parentFile, UUID.randomUUID().toString() + ".jpg")
        val result = PhotoWork(file)
        try {
            if (edits.isEmpty()) source.copyTo(file)
            else {
                val image = render(edits, false)
                try {
                    image.compressJpeg(file)
                    check(result.directory.mkdirs())
                    source.copyTo(result.original)
                    val json =
                        JSONObject()
                            .put("version", 1)
                            .put("outputWidth", image.width)
                            .put("outputHeight", image.height)
                            .put(
                                "layers",
                                JSONArray().apply { edits.forEach { put(it.encoded()) } },
                            )
                    result.recipe.writeText(json.toString())
                } finally {
                    image.recycle()
                }
            }
            return file
        } catch (error: Exception) {
            result.delete()
            throw error
        }
    }

    fun delete() {
        if (rendered.parentFile?.name != "hiking-photos") return
        rendered.delete()
        original.delete()
        recipe.delete()
        directory.delete()
    }

    private fun Bitmap.compressJpeg(file: File) {
        file.outputStream().buffered().use { check(compress(Bitmap.CompressFormat.JPEG, 92, it)) }
    }
}
