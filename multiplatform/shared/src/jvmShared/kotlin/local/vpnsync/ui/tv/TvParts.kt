// Pieces of the TV app's screens: made for a remote (what has the focus is plain from across the room) and for 1080p at
// three metres (nothing smaller than 15 sp, 48 by 27 dp free at the edges, which some TVs cut off).
//
// The rule they follow: a panel is a group of things that belong together, a row in it can be pressed, and white is where
// the remote is. Nothing moves or grows, so names and numbers stay in their columns.
package local.vpnsync.ui.tv

import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.BringIntoViewSpec
import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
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
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.palette

/** Something to press: with the focus it's white with dark text, whatever it is without. */
@Composable
internal fun TvPress(
    onClick: () -> Unit, modifier: Modifier = Modifier, fill: Color = palette.pill, ink: Color = MaterialTheme.colorScheme.onSurface,
    radius: Dp = 16.dp, edge: Boolean = true, role: Role = Role.Button, middle: Boolean = false, low: Boolean = false,
    content: @Composable RowScope.(focused: Boolean) -> Unit,
) {
    val source = remember { MutableInteractionSource() }
    // (not from [source]: that misses a focus that comes before it's listened to, and the button then looks as if it had none)
    var focused by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(radius)
    Row(
        modifier.clip(shape).background(if (focused) Color.White else fill)
            .border(1.dp, if (focused) Color.White else if (edge) palette.rim else Color.Transparent, shape)
            .onFocusChanged { focused = it.isFocused }.clickable(source, null, role = role, onClick = onClick)
            .heightIn(min = if (low) 38.dp else 52.dp).padding(horizontal = if (low) 14.dp else 20.dp, vertical = if (low) 6.dp else 9.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = if (middle) Arrangement.spacedBy(12.dp, Alignment.CenterHorizontally) else Arrangement.spacedBy(14.dp),
    ) {
        CompositionLocalProvider(LocalContentColor provides if (focused) FOCUS_INK else ink) { content(focused) }
    }
}

/** A button that stands alone: an icon and a word. */
@Composable
internal fun TvButton(text: String, icon: String?, onClick: () -> Unit, modifier: Modifier = Modifier, main: Boolean = false, size: Int = 18) {
    TvPress(onClick, modifier, fill = if (main) palette.accent else palette.pill, ink = if (main) Color.White else MaterialTheme.colorScheme.onSurface, middle = true) {
        if (icon != null) LucideIcon(icon, size = (size + 4).dp)
        Text(text, fontSize = size.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}

/** What belongs together, in one panel under its name; [note] is at the right of the name. */
@Composable
internal fun TvGroup(title: String?, modifier: Modifier = Modifier, note: String? = null, content: @Composable ColumnScope.() -> Unit) {
    val shape = RoundedCornerShape(22.dp)
    Column(modifier) {
        if (title != null) Row(Modifier.fillMaxWidth().padding(start = 26.dp, end = 26.dp, bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(title, Modifier.weight(1f), fontSize = 16.sp, fontWeight = FontWeight.SemiBold, color = palette.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (note != null) Text(note, fontSize = 16.sp, color = palette.secondary, maxLines = 1)
        }
        Column(Modifier.fillMaxWidth().clip(shape).background(palette.panel).border(1.dp, palette.rim, shape).padding(6.dp), content = content)
    }
}

/** A row of a [TvGroup] that can be pressed. */
@Composable
internal fun TvRow(onClick: () -> Unit, modifier: Modifier = Modifier, role: Role = Role.Button, content: @Composable RowScope.(focused: Boolean) -> Unit) =
    TvPress(onClick, modifier.fillMaxWidth(), fill = Color.Transparent, edge = false, role = role, content = content)

/** A row's name, and at its end what OK does there. */
@Composable
internal fun RowScope.TvName(text: String) = Text(text, Modifier.weight(1f), fontSize = 19.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)

@Composable
internal fun TvEnd(icon: String, focused: Boolean) = LucideIcon(icon, size = 20.dp, tint = LocalContentColor.current.copy(alpha = if (focused) 1f else 0.45f))

/** A switch to look at: the row it's in is what's pressed. */
@Composable
internal fun TvSwitch(on: Boolean) = Box(Modifier.size(46.dp, 26.dp).clip(CircleShape).background(if (on) palette.accent else LocalContentColor.current.copy(alpha = 0.28f))) {
    val x by animateFloatAsState(if (on) 23f else 3f)
    Box(Modifier.offset(x.dp, 3.dp).size(20.dp).clip(CircleShape).background(Color.White))
}

/** A list goes on past its edge: it fades there instead of being cut. */
internal fun Modifier.fades(before: () -> Boolean, after: () -> Boolean): Modifier =
    graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }.drawWithContent {
        drawContent()
        val h = 30.dp.toPx().coerceAtMost(size.height / 3)
        if (before()) drawRect(Brush.verticalGradient(listOf(Color.Transparent, Color.Black), 0f, h), blendMode = BlendMode.DstIn)
        if (after()) drawRect(Brush.verticalGradient(listOf(Color.Black, Color.Transparent), size.height - h, size.height), blendMode = BlendMode.DstIn)
    }

/** In a list what has the focus keeps some room to its edge: so it's never in the fade, and the next one shows. */
@OptIn(ExperimentalFoundationApi::class)
private val ROOM = object : BringIntoViewSpec {
    override fun calculateScrollDistance(offset: Float, size: Float, containerSize: Float): Float {
        val room = minOf(containerSize * 0.2f, (containerSize - size) / 2).coerceAtLeast(0f)
        return when {
            offset < room -> offset - room
            offset + size > containerSize - room -> offset + size - containerSize + room
            else -> 0f
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun WithRoom(content: @Composable () -> Unit) = CompositionLocalProvider(LocalBringIntoViewSpec provides ROOM, content = content)

internal val FOCUS_INK = Color(0xFF16142D)

/** A screen: the backdrop to the edges, what's on it inside the part every TV shows. */
@Composable
internal fun TvScreen(modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    Box(modifier.padding(horizontal = 48.dp, vertical = 27.dp)) { WithRoom(content) }
}

/** Something is going on: in the colour of the words beside it, so it's seen on white too. */
@Composable
internal fun TvSpinner(size: Dp) = CircularProgressIndicator(Modifier.size(size), strokeWidth = 3.dp, color = LocalContentColor.current, trackColor = LocalContentColor.current.copy(alpha = 0.22f))
