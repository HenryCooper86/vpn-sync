package local.vpnsync.ui.settings

// Small pieces the settings screens share: a titled group of rows (as the iPhone's Form sections), a row you press,
// a text field with a label, a primary button with progress, and an error line. Internal: not for other screens.

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import local.vpnsync.ui.Card
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.mainButtonColors
import local.vpnsync.ui.palette

/** A header, a card of rows and a footnote: one section of a settings page. */
@Composable
internal fun Section(header: String? = null, footer: String? = null, content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxWidth().padding(top = 14.dp)) {
        if (header != null) {
            Text(
                header, style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.padding(start = 6.dp, bottom = 6.dp),
            )
        }
        Card(padding = 0.dp) { content() }
        if (footer != null) Footnote(footer)
    }
}

@Composable
internal fun Footnote(text: String, color: Color = MaterialTheme.colorScheme.onSurfaceVariant) {
    Text(text, style = MaterialTheme.typography.bodySmall, color = color, modifier = Modifier.padding(start = 6.dp, end = 6.dp, top = 6.dp))
}

/** A thin line between two rows of a group. */
@Composable
internal fun RowDivider() = HorizontalDivider(Modifier.padding(start = 16.dp), color = MaterialTheme.colorScheme.outlineVariant)

/** One row of a group: [icon] and text, pressable when [onClick] is given; [trailing] at the end. */
@Composable
internal fun SettingsRow(
    title: String,
    subtitle: String? = null,
    icon: String? = null,
    tint: Color = MaterialTheme.colorScheme.primary,
    titleColor: Color = MaterialTheme.colorScheme.onSurface,
    enabled: Boolean = true,
    onClick: (() -> Unit)? = null,
    trailing: @Composable (() -> Unit)? = null,
) {
    val press = if (onClick != null && enabled) Modifier.clickable(onClick = onClick) else Modifier
    Row(
        Modifier.fillMaxWidth().then(press).heightIn(min = 48.dp).padding(horizontal = 16.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (icon != null) LucideIcon(icon, size = 18.dp, tint = if (enabled) tint else MaterialTheme.colorScheme.onSurfaceVariant)
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyLarge, color = if (enabled) titleColor else MaterialTheme.colorScheme.onSurfaceVariant, fontWeight = if (subtitle != null) FontWeight.Medium else null)
            if (subtitle != null) Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        trailing?.invoke()
    }
}

/** A filled button across the page; shows progress instead of its icon while [working]. */
@Composable
internal fun PrimaryButton(text: String, enabled: Boolean = true, working: Boolean = false, onClick: () -> Unit) {
    Button(onClick, Modifier.fillMaxWidth().heightIn(min = 48.dp), enabled = enabled && !working, colors = mainButtonColors()) {
        if (working) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp, color = Color.White)
        else Text(text, fontWeight = FontWeight.SemiBold)
    }
}

/** What went wrong, in red under a field or a button. */
@Composable
internal fun ErrorLine(text: String?) {
    if (text != null) Text(text, style = MaterialTheme.typography.bodySmall, color = palette.danger, modifier = Modifier.padding(start = 6.dp, top = 6.dp))
}

/**
 * An icon button at a row's end, its icon at the row's edge as a switch or a value is there: a button's touch area is
 * 48 dp with the icon in its middle, which left the icon 15 dp further in than everything else at that edge.
 */
@Composable
internal fun TrailingIconButton(icon: String, label: String, tint: Color, onClick: () -> Unit) {
    IconButton(onClick, Modifier.offset(x = 15.dp).semantics { contentDescription = label }) { LucideIcon(icon, size = 18.dp, tint = tint) }
}
