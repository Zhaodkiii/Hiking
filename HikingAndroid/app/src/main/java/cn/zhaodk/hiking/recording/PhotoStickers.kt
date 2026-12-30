package cn.zhaodk.hiking.recording

import android.content.res.AssetManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.unit.*
import cn.zhaodk.hiking.core.tr
import java.time.LocalTime
import java.util.Locale
import kotlin.math.*

/** Asset names are a fixed allowlist. An edit file cannot supply a filesystem path. */
internal class StickerDeck(private val assets: AssetManager) {
    private val sheets = mutableMapOf<Int, Bitmap>()

    @Synchronized
    fun image(index: Int): Bitmap {
        require(index in 1..6)
        return sheets.getOrPut(index) {
            assets.open("stickers/second_camera_sticker_00$index.png").use {
                requireNotNull(BitmapFactory.decodeStream(it))
            }
        }
    }
}

internal fun PhotoEdit.moved(dx: Float, dy: Float, zoom: Float, turn: Float): PhotoEdit {
    if (!dx.isFinite() || !dy.isFinite() || !zoom.isFinite() || !turn.isFinite()) return this
    val point = points.last()
    return copy(
        points =
            listOf(UnitPoint((point.x + dx).coerceIn(0f, 1f), (point.y + dy).coerceIn(0f, 1f))),
        scale = (scale * zoom).coerceIn(.25f, 4f),
        degrees = (degrees + turn) % 360f,
    )
}

internal fun PhotoEdit.nextStyle(): PhotoEdit =
    when (text) {
        "digital" -> copy(style = (style + 1) % 5)
        "analog" -> copy(style = (style + 1) % 4)
        else -> this
    }

internal fun PhotoEdit.paintSticker(canvas: Canvas, w: Float, h: Float, deck: StickerDeck?) {
    val size = min(w, h) * .28f * scale
    val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    val position = points.last()
    canvas.save()
    try {
        canvas.translate(w * position.x, h * position.y)
        canvas.rotate(degrees)
        canvas.scale(size / 100f, size / 100f)
        paint.typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        paint.textAlign = Paint.Align.CENTER
        when (text) {
            "digital" -> {
                if (style >= 2) {
                    paint.color =
                        when (style) {
                            2 -> 0x66ffffff
                            3 -> 0x66000000
                            else -> 0x99000000.toInt()
                        }
                    canvas.drawRoundRect(-56f, -23f, 56f, 23f, 9f, 9f, paint)
                }
                paint.color =
                    when (style) {
                        1 -> android.graphics.Color.BLACK
                        4 -> 0xffff7629.toInt()
                        else -> android.graphics.Color.WHITE
                    }
                paint.textSize = 34f
                canvas.drawText(
                    String.format(Locale.ROOT, "%02d:%02d", minutes / 60, minutes % 60),
                    0f,
                    12f,
                    paint,
                )
            }
            "analog" -> {
                val rim = style >= 2
                val ink = if (rim) android.graphics.Color.WHITE else android.graphics.Color.BLACK
                paint.color =
                    when (style) {
                        2 -> 0xff303744.toInt()
                        3 -> 0xff123946.toInt()
                        else -> android.graphics.Color.WHITE
                    }
                canvas.drawCircle(0f, 0f, 49f, paint)
                paint.color = ink
                paint.textSize = 10f
                for (index in 0 until 60) {
                    val angle = index * PI / 30
                    val major = index % 5 == 0
                    paint.strokeWidth = if (major) 2f else .65f
                    val from = if (major) 40f else 44f
                    val dx = sin(angle).toFloat()
                    val dy = -cos(angle).toFloat()
                    canvas.drawLine(from * dx, from * dy, 46 * dx, 46 * dy, paint)
                    if (major && (style == 0 || rim && index % 15 == 0)) {
                        canvas.drawText(
                            (if (index == 0) 12 else index / 5).toString(),
                            33f * dx,
                            33f * dy + 3,
                            paint,
                        )
                    }
                }
                fun hand(angle: Double, length: Float, stroke: Float) {
                    paint.strokeWidth = stroke
                    paint.strokeCap = Paint.Cap.ROUND
                    canvas.drawLine(
                        0f,
                        0f,
                        length * sin(angle).toFloat(),
                        -length * cos(angle).toFloat(),
                        paint,
                    )
                }
                hand(minutes * PI / 360, 23f, 4f)
                hand(minutes * PI / 30, 34f, 2.5f)
                paint.color = 0xffff7629.toInt()
                canvas.drawCircle(0f, 0f, 3f, paint)
            }
            else -> {
                val image = requireNotNull(deck).image(text.toInt())
                canvas.drawBitmap(image, null, RectF(-50f, -50f, 50f, 50f), paint)
            }
        }
    } finally {
        canvas.restore()
    }
}

@Composable
internal fun StickerPicker(deck: StickerDeck, dismiss: () -> Unit, select: (PhotoEdit) -> Unit) {
    val choices = remember {
        val time = LocalTime.now()
        listOf("digital", "analog", "1", "2", "3", "4", "5", "6").map {
            PhotoEdit(
                EditKind.Sticker,
                listOf(UnitPoint(.5f, .5f)),
                text = it,
                minutes = time.hour * 60 + time.minute,
            )
        }
    }
    AlertDialog(
        onDismissRequest = dismiss,
        title = { Text(tr("贴纸", "Stickers")) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                choices.chunked(2).forEach { pair ->
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        pair.forEach { layer ->
                            Surface(
                                onClick = { select(layer) },
                                modifier = Modifier.weight(1f).height(83.dp),
                                color = androidx.compose.ui.graphics.Color(0xff34363b),
                                shape = RoundedCornerShape(15.dp),
                            ) {
                                Box(contentAlignment = Alignment.Center) {
                                    androidx.compose.foundation.Canvas(Modifier.fillMaxSize()) {
                                        drawIntoCanvas {
                                            layer
                                                .copy(scale = 2.6f)
                                                .paintSticker(
                                                    it.nativeCanvas,
                                                    size.width,
                                                    size.height,
                                                    deck,
                                                )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = dismiss) { Text(tr("取消", "Cancel")) } },
    )
}
