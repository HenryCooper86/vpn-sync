// The app's look, the same as the Mac and iPhone apps and the website's demo: a dusk backdrop (indigo to violet; a
// pale version on Light), flat cards with a hairline edge, pills, purple main buttons, and the colours that carry
// meaning (online green, download blue, upload orange, the "other" purple). Light and dark follow the system.
package local.vpnsync.ui

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.ButtonColors
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButtonColors
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SwitchColors
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color

/** Colours that mean something, and the look's own, the same as the Mac and iPhone apps. */
class Palette(val dark: Boolean) {
    val online = if (dark) Color(0xFF1BAF7A) else Color(0xFF16A06E)
    val other = Color(0xFFA68CFA)
    /** The server's traffic per day, and with it the trends (violet). */
    val daily = if (dark) Color(0xFF9085E9) else Color(0xFF6250D6)
    val download = if (dark) Color(0xFF4A86F5) else Color(0xFF3D7CF2)
    val upload = if (dark) Color(0xFFEE8A3C) else Color(0xFFE57B2A)
    val warning = if (dark) Color(0xFFFF9F0A) else Color(0xFFFF9500)
    /** Red text and marks; [dangerFill] is the red of a button with white text on it. */
    val danger = if (dark) Color(0xFFFF6B6B) else Color(0xFFE5484D)
    val dangerFill = Color(0xFFE5484D)
    val offline = Color(0xFF8A87A8)
    /** The grey of secondary text. */
    val secondary = if (dark) Color(0x9EFFFFFF) else Color(0xFF5D5A78)

    /** Main buttons and switches (white on it, on both backdrops); [accentInk] is the accent as text. */
    val accent = Color(0xFF5B4EE0)
    val accentInk = if (dark) Color(0xFFB3AAFF) else Color(0xFF5B4EE0)
    /** The backdrop from the top left to the bottom right, and the soft light in its top left corner. */
    val top = if (dark) Color(0xFF2C245F) else Color(0xFFEFEDFB)
    val mid = if (dark) Color(0xFF1D1A44) else Color(0xFFF4F3FB)
    val bottom = if (dark) Color(0xFF142142) else Color(0xFFEAEEFA)
    val glow = if (dark) Color(0x47606EFF) else Color(0x29606EFF)
    /** A card and its edge, a pill, a segmented control's track and its chosen part, the ring around an avatar's dot. */
    val panel = if (dark) Color(0x12FFFFFF) else Color(0xBDFFFFFF)
    val rim = if (dark) Color(0x21FFFFFF) else Color(0xFFDCD9EC)
    val pill = if (dark) Color(0x1AFFFFFF) else Color(0xEBFFFFFF)
    val track = if (dark) Color(0x14FFFFFF) else Color(0x1216142D)
    val chosen = if (dark) Color(0xF0FFFFFF) else Color.White
    val chosenInk = if (dark) Color(0xFF231D4F) else Color(0xFF16142D)
    val ring = if (dark) Color(0xFF211C4C) else Color(0xFFF4F3FB)
}

val LocalPalette = staticCompositionLocalOf { Palette(false) }

// (Material's own pieces take these: menus, dialogs and fields need solid colours, so the containers are the
// backdrop's colours a step lighter each, not the cards' see-through white.)
private val light: ColorScheme = lightColorScheme(
    primary = Color(0xFF5B4EE0), onPrimary = Color.White,
    primaryContainer = Color(0xFFE4E1FB), onPrimaryContainer = Color(0xFF231D4F),
    secondary = Color(0xFF5D5A78), onSecondary = Color.White,
    secondaryContainer = Color(0xFFE4E1FB), onSecondaryContainer = Color(0xFF231D4F),
    tertiary = Color(0xFF16A06E),
    background = Color(0xFFF4F3FB), onBackground = Color(0xFF16142D),
    surface = Color(0xFFF4F3FB), onSurface = Color(0xFF16142D),
    surfaceContainerLowest = Color.White, surfaceContainerLow = Color(0xFFFBFAFF),
    surfaceContainer = Color.White, surfaceContainerHigh = Color(0xFFF8F7FD), surfaceContainerHighest = Color(0xFFECEAF7),
    surfaceVariant = Color(0xFFE9E7F5), onSurfaceVariant = Color(0xFF5D5A78),
    outline = Color(0xFFA9A5C6), outlineVariant = Color(0xFFDCD9EC),
    error = Color(0xFFE5484D),
)

private val dark: ColorScheme = darkColorScheme(
    primary = Color(0xFFB3AAFF), onPrimary = Color(0xFF231D4F),
    primaryContainer = Color(0xFF4A3FB8), onPrimaryContainer = Color(0xFFEDEBFF),
    secondary = Color(0xFFB9B6D6), onSecondary = Color(0xFF231D4F),
    secondaryContainer = Color(0xFF3F3884), onSecondaryContainer = Color(0xFFEDEBFF),
    tertiary = Color(0xFF1BAF7A),
    background = Color(0xFF1D1A44), onBackground = Color(0xFFF3F2FA),
    surface = Color(0xFF1D1A44), onSurface = Color(0xFFF3F2FA),
    surfaceContainerLowest = Color(0xFF191639), surfaceContainerLow = Color(0xFF25214F),
    surfaceContainer = Color(0xFF2B2759), surfaceContainerHigh = Color(0xFF322D66), surfaceContainerHighest = Color(0xFF3A3573),
    surfaceVariant = Color(0xFF342F6A), onSurfaceVariant = Color(0xFFADAACB),
    outline = Color(0xFF827EAA), outlineVariant = Color(0x1FFFFFFF),
    error = Color(0xFFFF6B6B),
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

/** What sits behind every screen and sheet: the dusk gradient with a soft light in its top left corner. */
@Composable
fun Modifier.backdrop(): Modifier {
    val p = palette
    return drawBehind {
        drawRect(Brush.linearGradient(0f to p.top, 0.55f to p.mid, 1f to p.bottom,
            start = Offset(size.width * 0.2f, 0f), end = Offset(size.width * 0.8f, size.height)))
        drawRect(Brush.radialGradient(listOf(p.glow, p.glow.copy(alpha = 0f)),
            center = Offset(size.width * 0.1f, 0f), radius = maxOf(size.width, size.height) * 0.7f))
    }
}

/** A main button: the accent with white text (Material's own would be pale on the dark backdrop). */
@Composable
fun mainButtonColors(): ButtonColors = ButtonDefaults.buttonColors(containerColor = palette.accent, contentColor = Color.White)

/** A switch: the accent when on, a white knob. */
@Composable
fun switchColors(): SwitchColors = SwitchDefaults.colors(
    checkedTrackColor = palette.accent, checkedThumbColor = Color.White, checkedBorderColor = Color.Transparent,
    uncheckedTrackColor = palette.track, uncheckedThumbColor = if (palette.dark) Color(0xFFCFCDE6) else Color.White, uncheckedBorderColor = palette.rim,
)

/** Segmented buttons: a faint track, the chosen part white (as the Mac's tabs). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun segmentColors(): SegmentedButtonColors {
    val p = palette
    return SegmentedButtonDefaults.colors(
        activeContainerColor = p.chosen, activeContentColor = p.chosenInk, activeBorderColor = p.rim,
        inactiveContainerColor = p.track, inactiveContentColor = MaterialTheme.colorScheme.onSurface, inactiveBorderColor = p.rim,
    )
}
