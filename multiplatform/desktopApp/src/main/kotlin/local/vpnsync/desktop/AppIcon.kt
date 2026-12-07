package local.vpnsync.desktop

import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.compose.ui.graphics.vector.group
import androidx.compose.ui.unit.dp

/**
 * The window's icon, the Mac icon's idea (app/make-icon.swift): a light shield on a midnight tile with a cyan key
 * inside, from Lucide's shield and key-round. The Android launcher icon is the same drawing
 * (androidApp/src/main/res/drawable/ic_launcher_foreground.xml).
 */
object AppIcon {
    private const val SHIELD = "M20 13c0 5-3.5 7.5-7.66 8.95a1 1 0 0 1-.67-.01C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.24-2.72a1.17 1.17 0 0 1 1.52 0C14.51 3.81 17 5 19 5a1 1 0 0 1 1 1z"
    private const val KEY = "M2.586 17.414A2 2 0 0 0 2 18.828V21a1 1 0 0 0 1 1h3a1 1 0 0 0 1-1v-1a1 1 0 0 1 1-1h1a1 1 0 0 0 1-1v-1a1 1 0 0 1 1-1h.172a2 2 0 0 0 1.414-.586l.814-.814a6.5 6.5 0 1 0-4-4z"
    private const val KEY_HOLE = "M16,7.5a0.5,0.5 0 1,0 1,0a0.5,0.5 0 1,0 -1,0"
    private const val TILE = "M28,6H80A22,22 0 0 1 102,28V80A22,22 0 0 1 80,102H28A22,22 0 0 1 6,80V28A22,22 0 0 1 28,6Z"

    val image: ImageVector by lazy {
        ImageVector.Builder("VPN Sync", 108.dp, 108.dp, 108f, 108f).apply {
            addPath(addPathNodes(TILE), fill = Brush.verticalGradient(listOf(Color(0xFF1B3A5C), Color(0xFF0D1B2E)), 6f, 102f))
            group(scaleX = 2.6f, scaleY = 2.6f, translationX = 22.8f, translationY = 22.8f) {
                addPath(addPathNodes(SHIELD), fill = SolidColor(Color(0x24FFFFFF)), stroke = SolidColor(Color(0xFFD6F3FF)),
                    strokeLineWidth = 1.5f, strokeLineCap = StrokeCap.Round, strokeLineJoin = StrokeJoin.Round)
                group(scaleX = 0.42f, scaleY = 0.42f, translationX = 7.0f, translationY = 7.3f) {
                    for (d in listOf(KEY, KEY_HOLE)) {
                        addPath(addPathNodes(d), stroke = SolidColor(Color(0xFF67E8F9)), strokeLineWidth = 3.6f,
                            strokeLineCap = StrokeCap.Round, strokeLineJoin = StrokeJoin.Round)
                    }
                }
            }
        }.build()
    }
}
