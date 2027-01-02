package cn.zhaodk.hiking.explore

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.*
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp

internal enum class MapControl {
    Account,
    Teams,
    Layers,
    Locate,
}

@Composable
internal fun MapButton(symbol: MapControl, label: String, click: () -> Unit) {
    val dark = isSystemInDarkTheme()
    val color = if (dark) Color(0xffd8f4e0) else Color(0xff203c2d)
    val radius = if (symbol == MapControl.Locate) 50.dp else 54.dp
    val glass = if (dark) Color(0xff1f2521) else Color(0xfffffef9)
    Surface(
        shape = CircleShape,
        color = glass.copy(alpha = .80f),
        shadowElevation = 1.dp,
        border =
            BorderStroke(
                .7.dp,
                Brush.verticalGradient(listOf(Color.White.copy(.88f), Color.Gray.copy(.42f))),
            ),
    ) {
        Box(
            Modifier.size(radius)
                .clip(CircleShape)
                .clickable(role = Role.Button, onClick = click)
                .semantics { contentDescription = label },
            contentAlignment = Alignment.Center,
        ) {
            Canvas(Modifier.size(24.dp)) {
                val stroke = Stroke(1.65f, cap = StrokeCap.Round, join = StrokeJoin.Round)
                scale(size.width / 24f, pivot = Offset.Zero) {
                    when (symbol) {
                        MapControl.Account -> {
                            drawCircle(color, 9.25f, Offset(12f, 12f), style = stroke)
                            drawCircle(color, 3.25f, Offset(12f, 9.15f))
                            val shoulders =
                                Path().apply {
                                    moveTo(5.2f, 18.25f)
                                    cubicTo(6f, 13.4f, 18f, 13.4f, 18.8f, 18.25f)
                                    quadraticTo(12f, 24.6f, 5.2f, 18.25f)
                                    close()
                                }
                            drawPath(shoulders, color)
                        }
                        MapControl.Teams -> {
                            drawCircle(color, 3.4f, Offset(9f, 8f), style = stroke)
                            drawCircle(color, 2.9f, Offset(17.2f, 8.6f), style = stroke)
                            val shoulders = Path().apply {
                                moveTo(1.7f, 19.1f)
                                cubicTo(1.7f, 11.6f, 16.3f, 11.6f, 16.3f, 19.1f)
                                close()
                                moveTo(16.8f, 13.9f)
                                quadraticTo(22.2f, 14.2f, 22.2f, 18.5f)
                                lineTo(19f, 18.5f)
                            }
                            drawPath(shoulders, color, style = stroke)
                        }
                        MapControl.Layers -> {
                            val path =
                                Path().apply {
                                    moveTo(12f, 2.8f)
                                    lineTo(21.2f, 8.15f)
                                    lineTo(12f, 13.5f)
                                    lineTo(2.8f, 8.15f)
                                    close()
                                    moveTo(9.3f, 12f)
                                    lineTo(2.8f, 15.9f)
                                    lineTo(12f, 21.2f)
                                    lineTo(21.2f, 15.9f)
                                    lineTo(14.7f, 12f)
                                }
                            drawPath(path, color, style = stroke)
                        }
                        MapControl.Locate -> {
                            val path =
                                Path().apply {
                                    moveTo(19.1f, 4.9f)
                                    lineTo(4.8f, 11.8f)
                                    lineTo(12.2f, 11.8f)
                                    lineTo(12.2f, 19.3f)
                                    close()
                                }
                            drawPath(path, color, style = Stroke(1.32f, join = StrokeJoin.Round))
                        }
                    }
                }
            }
        }
    }
}

@Composable
internal fun SearchGlyph(color: Color) {
    Canvas(Modifier.size(21.dp)) {
        scale(size.width / 21f, pivot = Offset.Zero) {
            drawCircle(color, 5.9f, Offset(9f, 9f), style = Stroke(1.5f))
            drawLine(color, Offset(13.4f, 13.4f), Offset(18.2f, 18.2f), 1.8f, cap = StrokeCap.Round)
        }
    }
}
