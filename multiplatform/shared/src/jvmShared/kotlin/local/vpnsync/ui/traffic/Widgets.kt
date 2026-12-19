// Small pieces of the Traffic, Activity and report screens: the iPhone's text sizes, a segmented control, the
// download/upload split bar, and the grouped list sections of the report.
package local.vpnsync.ui.traffic

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import local.vpnsync.model.ReportMark
import local.vpnsync.ui.Card
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.palette

/** The iPhone's text styles (headline, subheadline, caption…), with digits that keep their width. */
internal object Ty {
    val headline = TextStyle(fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
    val title3 = TextStyle(fontSize = 20.sp, fontWeight = FontWeight.SemiBold, fontFeatureSettings = "tnum")
    val body = TextStyle(fontSize = 16.sp)
    val subhead = TextStyle(fontSize = 15.sp)
    val subheadSemi = TextStyle(fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
    val callout = TextStyle(fontSize = 15.sp)
    val caption = TextStyle(fontSize = 12.sp)
    val captionSemi = TextStyle(fontSize = 12.sp, fontWeight = FontWeight.SemiBold, fontFeatureSettings = "tnum")
    val captionMedium = TextStyle(fontSize = 12.sp, fontWeight = FontWeight.Medium)
    val caption2 = TextStyle(fontSize = 11.sp)
    val digits = TextStyle(fontFeatureSettings = "tnum")
}

/** Text in a style, in the secondary grey unless [color] says. */
@Composable
internal fun Secondary(text: String, style: TextStyle = Ty.caption, modifier: Modifier = Modifier) =
    Text(text, style = style, color = palette.secondary, modifier = modifier)

/** The Mac's tabs: a faint capsule track, the chosen one a white pill. */
@Composable
internal fun <T> Segmented(options: List<Pair<T, String>>, selected: T, onSelect: (T) -> Unit, modifier: Modifier = Modifier, fill: Boolean = false) {
    Row(
        modifier.clip(CircleShape).background(palette.track).padding(2.dp),
        horizontalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        for ((value, title) in options) {
            val on = value == selected
            Box(
                Modifier.then(if (fill) Modifier.weight(1f) else Modifier)
                    .clip(CircleShape)
                    .background(if (on) palette.chosen else Color.Transparent)
                    .clickable(role = Role.Tab) { onSelect(value) }
                    .padding(horizontal = 14.dp, vertical = 5.dp),
                contentAlignment = Alignment.Center,
            ) {
                Text(title, style = Ty.caption.copy(fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal, fontSize = 13.sp), maxLines = 1,
                    color = if (on) palette.chosenInk else MaterialTheme.colorScheme.onSurface)
            }
        }
    }
}

/** A thin bar: download then upload, as long as [total] is of [top]. */
@Composable
internal fun SplitBar(down: Long, up: Long, total: Long, top: Long, modifier: Modifier = Modifier) {
    val p = palette
    Canvas(modifier.fillMaxWidth().height(6.dp)) {
        if (top <= 0) return@Canvas
        val w = size.width * (total.toDouble() / top.toDouble()).toFloat()
        val downW = if (total > 0) w * (down.toDouble() / total.toDouble()).toFloat() else 0f
        val gap = 2.dp.toPx()
        val r = CornerRadius(size.height / 2)
        val dw = maxOf(downW, if (down > 0) 3.dp.toPx() else 0f)
        val uw = maxOf(w - downW - gap, if (up > 0) 3.dp.toPx() else 0f)
        if (dw > 0f) drawRoundRect(p.download, Offset.Zero, Size(dw, size.height), r)
        if (uw > 0f) drawRoundRect(p.upload, Offset(dw + gap, 0f), Size(uw, size.height), r)
    }
}

/** The mark's icon (an SF Symbol name the icon set knows) and colour. */
internal val ReportMark.iconName: String get() = when (this) {
    ReportMark.good -> "checkmark.circle.fill"
    ReportMark.warning -> "exclamationmark.triangle.fill"
    ReportMark.problem -> "xmark.octagon.fill"
    ReportMark.paused -> "pause.fill"
    ReportMark.unused -> "circle.dashed"
    ReportMark.info -> "info.circle"
}

@Composable
internal fun ReportMark.tint(): Color = when (this) {
    ReportMark.good -> palette.online
    ReportMark.warning, ReportMark.paused -> palette.warning
    ReportMark.problem -> palette.danger
    ReportMark.unused, ReportMark.info -> palette.secondary
}

/** A grouped list section as the iPhone's report lists have them: a small header, a card of rows, a footnote. */
@Composable
internal fun ListSection(header: String?, footer: String? = null, content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxWidth()) {
        if (header != null) Secondary(header, Ty.caption, Modifier.padding(start = 14.dp, bottom = 6.dp))
        Card(radius = 16.dp, padding = 0.dp, content = content)
        if (footer != null) Secondary(footer, Ty.caption, Modifier.padding(start = 14.dp, end = 14.dp, top = 6.dp))
    }
}

/** One row of a [ListSection]; [divider] draws the line above it (all but the first). */
@Composable
internal fun ListRow(divider: Boolean, onClick: (() -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) {
    if (divider) HorizontalDivider(Modifier.padding(start = 14.dp), color = MaterialTheme.colorScheme.outlineVariant)
    Column(
        Modifier.fillMaxWidth().then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier).padding(horizontal = 14.dp, vertical = 10.dp),
        content = content,
    )
}

/** A line of a section with a label on the left and a value on the right. */
@Composable
internal fun LabeledRow(divider: Boolean, label: String, value: String) = ListRow(divider) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(label, style = Ty.body, modifier = Modifier.weight(1f))
        Text(value, style = Ty.body.merge(Ty.digits), color = palette.secondary)
    }
}

/** A coloured capsule saying how a device did: its mark's icon and the verdict's name. */
@Composable
internal fun VerdictBadge(mark: ReportMark, label: String) {
    val c = mark.tint()
    Row(
        Modifier.clip(CircleShape).background(c.copy(alpha = 0.15f)).padding(horizontal = 8.dp, vertical = 3.dp)
            .semantics { contentDescription = label },
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        LucideIcon(mark.iconName, size = 12.dp, tint = c)
        Text(label, style = Ty.captionSemi, color = c)
    }
}

@Composable
internal fun Gap(h: Int) = androidx.compose.foundation.layout.Spacer(Modifier.height(h.dp))

@Composable
internal fun Dot(color: Color, size: Int = 7) = Box(Modifier.width(size.dp).height(size.dp).clip(CircleShape).background(color))
