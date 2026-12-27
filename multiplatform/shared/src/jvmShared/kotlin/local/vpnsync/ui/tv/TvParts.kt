// Pieces of the TV app's screens: made for a remote (what has the focus is plain from across the room) and for 1080p at
// three metres (nothing smaller than 14 sp, 48 by 27 dp free at the edges, which some TVs cut off).
package local.vpnsync.ui.tv

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.palette

/** Something to press: with the focus it's white with dark text and a little larger, whatever it is without. */
@Composable
internal fun TvPress(
    onClick: () -> Unit, modifier: Modifier = Modifier, fill: Color = palette.pill, ink: Color = MaterialTheme.colorScheme.onSurface,
    radius: Dp = 16.dp, grow: Float = 1.04f, role: Role = Role.Button, content: @Composable RowScope.(focused: Boolean) -> Unit,
) {
    val source = remember { MutableInteractionSource() }
    // (not from [source]: that misses a focus that comes before it's listened to, and the button then looks as if it had none)
    var focused by remember { mutableStateOf(false) }
    val size by animateFloatAsState(if (focused) grow else 1f)
    val shape = RoundedCornerShape(radius)
    Row(
        modifier.scale(size).clip(shape).background(if (focused) Color.White else fill)
            .border(1.dp, if (focused) Color.White else palette.rim, shape)
            .onFocusChanged { focused = it.isFocused }.clickable(source, null, role = role, onClick = onClick)
            .heightIn(min = 52.dp).padding(horizontal = 20.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        CompositionLocalProvider(LocalContentColor provides if (focused) FOCUS_INK else ink) { content(focused) }
    }
}

/** An icon and a word. */
@Composable
internal fun TvButton(text: String, icon: String?, onClick: () -> Unit, modifier: Modifier = Modifier, main: Boolean = false, size: Int = 18) {
    TvPress(onClick, modifier, fill = if (main) palette.accent else palette.pill, ink = if (main) Color.White else MaterialTheme.colorScheme.onSurface) {
        if (icon != null) LucideIcon(icon, size = (size + 4).dp)
        Text(text, fontSize = size.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}

internal val FOCUS_INK = Color(0xFF16142D)

/** A screen: the backdrop to the edges, what's on it inside the part every TV shows. */
@Composable
internal fun TvScreen(modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    Box(modifier.padding(horizontal = 48.dp, vertical = 27.dp)) { content() }
}
