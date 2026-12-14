// The app's look: Material 3, light and dark with the system, and the colours that carry meaning in the Apple
// apps (online green, download blue, upload orange, the "other" purple).
package local.vpnsync.ui

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color

/** Colours that mean something, the same as the Mac and iPhone apps. */
class Palette(val dark: Boolean) {
    val online = Color(0xFF1CB07A)
    val other = Color(0xFFA68CFA)
    /** The server's traffic per day, and with it the trends (violet). */
    val daily = if (dark) Color(0xFF9085E9) else Color(0xFF6250D6)
    val download = if (dark) Color(0xFF0A84FF) else Color(0xFF007AFF)
    val upload = if (dark) Color(0xFFFF9F0A) else Color(0xFFFF9500)
    val warning = if (dark) Color(0xFFFF9F0A) else Color(0xFFFF9500)
    val danger = if (dark) Color(0xFFFF453A) else Color(0xFFFF3B30)
    val offline = if (dark) Color(0xFF636366) else Color(0xFFAEAEB2)
    /** The grey of secondary text. */
    val secondary = if (dark) Color(0x99EBEBF5) else Color(0x993C3C43)
}

val LocalPalette = staticCompositionLocalOf { Palette(false) }

private val light: ColorScheme = lightColorScheme(
    primary = Color(0xFF007AFF), onPrimary = Color.White,
    primaryContainer = Color(0xFFD6E6FF), onPrimaryContainer = Color(0xFF00214D),
    secondary = Color(0xFF5B6475), tertiary = Color(0xFF1CB07A),
    background = Color(0xFFF2F2F7), onBackground = Color(0xFF111114),
    surface = Color(0xFFF2F2F7), onSurface = Color(0xFF111114),
    surfaceContainerLowest = Color.White, surfaceContainerLow = Color(0xFFFAFAFC),
    surfaceContainer = Color.White, surfaceContainerHigh = Color(0xFFF7F7FA), surfaceContainerHighest = Color(0xFFEDEDF2),
    surfaceVariant = Color(0xFFE9E9EE), onSurfaceVariant = Color(0xFF5E5E66),
    outline = Color(0xFFC7C7CC), outlineVariant = Color(0xFFE2E2E7),
    error = Color(0xFFFF3B30),
)

private val dark: ColorScheme = darkColorScheme(
    primary = Color(0xFF0A84FF), onPrimary = Color.White,
    primaryContainer = Color(0xFF0B3B73), onPrimaryContainer = Color(0xFFD6E6FF),
    secondary = Color(0xFFA9B1C2), tertiary = Color(0xFF1CB07A),
    background = Color(0xFF0E0E11), onBackground = Color(0xFFF2F2F5),
    surface = Color(0xFF0E0E11), onSurface = Color(0xFFF2F2F5),
    surfaceContainerLowest = Color(0xFF141418), surfaceContainerLow = Color(0xFF18181C),
    surfaceContainer = Color(0xFF1C1C21), surfaceContainerHigh = Color(0xFF232329), surfaceContainerHighest = Color(0xFF2C2C33),
    surfaceVariant = Color(0xFF2C2C33), onSurfaceVariant = Color(0xFFA1A1AA),
    outline = Color(0xFF48484F), outlineVariant = Color(0xFF34343A),
    error = Color(0xFFFF453A),
)

/** The app's theme; [darkTheme] follows the system unless a preview or test says otherwise. */
@Composable
fun VPNSyncTheme(darkTheme: Boolean = isSystemInDarkTheme(), content: @Composable () -> Unit) {
    CompositionLocalProvider(LocalPalette provides Palette(darkTheme)) {
        MaterialTheme(colorScheme = if (darkTheme) dark else light, content = content)
    }
}

/** The palette of the current theme. */
val palette: Palette @Composable get() = LocalPalette.current
