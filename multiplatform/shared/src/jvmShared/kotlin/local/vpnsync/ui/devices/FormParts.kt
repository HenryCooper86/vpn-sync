// The iPhone's grouped lists (Form, List sections) in Material terms, for the sheets of this package: a header,
// a rounded card of rows with dividers, and a footnote under it. Internal: other packages have their own.
package local.vpnsync.ui.devices

import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.Key
import local.vpnsync.ui.LocalRemote
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Menu
import local.vpnsync.ui.Switch
import local.vpnsync.ui.palette
import local.vpnsync.ui.segmentColors

/** The rows of one section, collected so the section can put its dividers between them. */
internal class SectionScope {
    val rows = mutableListOf<@Composable () -> Unit>()
    fun row(content: @Composable () -> Unit) { rows += content }
}

/** A header, a card of rows and a footnote: one section of a form. Nothing is drawn when it has no rows. */
@Composable
internal fun FormSection(
    header: String? = null,
    footer: String? = null,
    footerColor: Color? = null,
    padding: Dp = 0.dp,
    build: SectionScope.() -> Unit,
) {
    val rows = SectionScope().apply(build).rows
    if (rows.isEmpty() && footer == null) return
    Column(Modifier.fillMaxWidth().padding(top = 14.dp)) {
        if (header != null) {
            Text(
                header, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(start = 12.dp, bottom = 6.dp),
            )
        }
        if (rows.isNotEmpty()) {
            Surface(
                Modifier.fillMaxWidth(), shape = RoundedCornerShape(22.dp), color = palette.panel, contentColor = MaterialTheme.colorScheme.onSurface,
                border = BorderStroke(1.dp, palette.rim),
            ) {
                Column(Modifier.padding(padding)) {
                    rows.forEachIndexed { i, r ->
                        if (i > 0) HorizontalDivider(Modifier.padding(start = 16.dp), thickness = 0.5.dp, color = MaterialTheme.colorScheme.outlineVariant)
                        r()
                    }
                }
            }
        }
        if (footer != null) {
            Text(
                footer, fontSize = 12.sp, lineHeight = 16.sp, color = footerColor ?: MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(start = 12.dp, end = 12.dp, top = 6.dp),
            )
        }
    }
}

/** A row's own padding. */
internal val RowPadding = Modifier.padding(horizontal = 16.dp, vertical = 12.dp)

/** A tappable row: an icon, a title, and what it holds, with a chevron when it opens something. */
@Composable
internal fun NavRow(icon: String, title: String, value: String?, onClick: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = onClick).heightIn(min = 48.dp).then(RowPadding),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        LucideIcon(icon, size = 20.dp, tint = MaterialTheme.colorScheme.primary)
        Text(title, fontSize = 16.sp, color = MaterialTheme.colorScheme.onSurface)
        // the rest of the row, with the value at its end: every row's value and chevron line up at the right edge
        // (a weighted spacer beside a weighted value split the room between them, so each ended somewhere else)
        Box(Modifier.weight(1f), contentAlignment = Alignment.CenterEnd) {
            if (value != null) Text(value, fontSize = 14.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.End)
        }
        LucideIcon("chevron.right", size = 16.dp, tint = MaterialTheme.colorScheme.outline)
    }
}

/** An accent-coloured action ("Pause Internet", "Set Last Day…"); red when it destroys something. */
@Composable
internal fun ActionRow(label: String, icon: String? = null, destructive: Boolean = false, enabled: Boolean = true, onClick: () -> Unit) {
    val color = (if (destructive) palette.danger else MaterialTheme.colorScheme.primary).let { if (enabled) it else it.copy(alpha = 0.4f) }
    Row(
        Modifier.fillMaxWidth().clickable(enabled = enabled, role = Role.Button, onClick = onClick).heightIn(min = 48.dp).then(RowPadding),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (icon != null) LucideIcon(icon, size = 20.dp, tint = color)
        Text(label, fontSize = 16.sp, color = color)
    }
}

/** "Today        5.42 GB" */
@Composable
internal fun ValueRow(label: String, value: String) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).then(RowPadding), verticalAlignment = Alignment.CenterVertically) {
        Text(label, fontSize = 16.sp)
        Spacer(Modifier.weight(1f))
        Text(value, fontSize = 16.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

/** A line or two of explanation inside a card. */
@Composable
internal fun NoteRow(text: String, color: Color = MaterialTheme.colorScheme.onSurfaceVariant) {
    Text(text, fontSize = 13.sp, lineHeight = 17.sp, color = color, modifier = Modifier.fillMaxWidth().then(RowPadding))
}

/** A spinner and what is going on. */
@Composable
internal fun ProgressRow(text: String) {
    Row(Modifier.fillMaxWidth().then(RowPadding), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Spinner()
        Text(text, fontSize = 15.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
internal fun Spinner(size: Dp = 18.dp) {
    CircularProgressIndicator(Modifier.size(size), strokeWidth = 2.dp, color = MaterialTheme.colorScheme.primary)
}

/** A small round button with an icon, for the end of a row (QR code, copy, share). */
@Composable
internal fun IconAction(icon: String, label: String, enabled: Boolean = true, onClick: () -> Unit) {
    // (a TV has nowhere to paste, share or open a page: what's handed over there is the QR code beside it)
    if (LocalRemote.current && icon in setOf("doc.on.doc", "square.and.arrow.up", "square.and.arrow.down", "external-link")) return
    Box(
        Modifier.size(40.dp).clip(CircleShape).clickable(enabled = enabled, role = Role.Button, onClick = onClick).semantics { contentDescription = label },
        contentAlignment = Alignment.Center,
    ) { LucideIcon(icon, size = 20.dp, tint = MaterialTheme.colorScheme.primary.let { if (enabled) it else it.copy(alpha = 0.4f) }) }
}

/** What went wrong, under the form. */
@Composable
internal fun FormError(text: String?) {
    if (text != null) Text(text, fontSize = 14.sp, color = palette.danger, modifier = Modifier.fillMaxWidth().padding(start = 12.dp, end = 12.dp, top = 12.dp))
}

/** A text field that sits in a row. */
@Composable
internal fun RowTextField(
    value: String, onChange: (String) -> Unit, placeholder: String, modifier: Modifier = Modifier,
    keyboard: KeyboardType = KeyboardType.Text, enabled: Boolean = true, singleLine: Boolean = true,
    align: TextAlign = TextAlign.Start, description: String? = null, sentences: Boolean = false,
) {
    Box(modifier.then(if (description != null) Modifier.semantics { contentDescription = description } else Modifier), contentAlignment = if (singleLine) Alignment.CenterStart else Alignment.TopStart) {
        BasicTextField(
            value, onChange, enabled = enabled, singleLine = singleLine,
            textStyle = TextStyle(fontSize = 16.sp, color = if (enabled) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant, textAlign = align),
            cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
            keyboardOptions = KeyboardOptions(keyboardType = keyboard, capitalization = if (sentences) KeyboardCapitalization.Sentences else KeyboardCapitalization.None),
            modifier = Modifier.fillMaxWidth(),
        )
        if (value.isEmpty()) Text(placeholder, fontSize = 16.sp, color = MaterialTheme.colorScheme.outline, textAlign = align, modifier = Modifier.fillMaxWidth())
    }
}

/** One choice out of a few, as segments (the iPhone's segmented Picker). */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun <T> Segments(options: List<Pair<T, String>>, selected: T, enabled: Boolean = true, modifier: Modifier = Modifier, onSelect: (T) -> Unit) {
    SingleChoiceSegmentedButtonRow(modifier) {
        options.forEachIndexed { i, (v, label) ->
            SegmentedButton(
                selected = v == selected, onClick = { onSelect(v) }, enabled = enabled,
                shape = SegmentedButtonDefaults.itemShape(i, options.size),
                label = { Text(label, fontSize = 13.sp, maxLines = 1) }, icon = {}, colors = segmentColors(),
            )
        }
    }
}

/** A row that picks one of several values from a menu (the iPhone's menu Picker). */
@Composable
internal fun <T> MenuPicker(label: String, options: List<Pair<T, String>>, selected: T, onSelect: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Row(
        Modifier.fillMaxWidth().clickable(role = Role.DropdownList) { open = true }.heightIn(min = 48.dp).then(RowPadding),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(label, fontSize = 16.sp)
        Spacer(Modifier.weight(1f))
        Box {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(options.firstOrNull { it.first == selected }?.second ?: "", fontSize = 16.sp, color = MaterialTheme.colorScheme.primary)
                LucideIcon("chevron.down", size = 14.dp, tint = MaterialTheme.colorScheme.primary)
            }
            Menu(open, { open = false }) {
                for ((v, text) in options) DropdownMenuItem(text = { Text(text) }, onClick = { open = false; onSelect(v) })
            }
        }
    }
}

/** A row with an on/off switch. */
@Composable
internal fun SwitchRow(label: String, on: Boolean, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).then(RowPadding), verticalAlignment = Alignment.CenterVertically) {
        Text(label, fontSize = 16.sp)
        Spacer(Modifier.weight(1f))
        Switch(on, onChange)
    }
}

/** The ticked or empty circle of a list that is chosen from. */
@Composable
internal fun Tick(on: Boolean, size: Dp = 24.dp) {
    if (on) {
        LucideIcon("checkmark.circle.fill", size = size, tint = MaterialTheme.colorScheme.primary,
            modifier = Modifier.semantics { contentDescription = local.vpnsync.tr("Selected") })
    } else {
        Box(Modifier.size(size).padding(1.dp).border(1.5.dp, MaterialTheme.colorScheme.outline, CircleShape)
            .semantics { contentDescription = local.vpnsync.tr("Not selected") })
    }
}

private val PRESSES = setOf(Key.Enter, Key.NumPadEnter, Key.DirectionCenter, Key.Spacebar)

/** Dims the form and takes its taps while work is going on. */
@Composable
internal fun BusyOverlay(busy: Boolean, content: @Composable () -> Unit) {
    Box {
        // (keys too: a remote's or a keyboard's press is no less one than a tap)
        Box(Modifier.alpha(if (busy) 0.55f else 1f).onPreviewKeyEvent { busy && it.key in PRESSES }) { content() }
        if (busy) {
            Box(Modifier.matchParentSize().pointerInput(Unit) {
                awaitPointerEventScope { while (true) awaitPointerEvent().changes.forEach { it.consume() } }
            })
        }
    }
}

/** A small pill that opens a menu of numbers (the hours and minutes of a time). */
@Composable
internal fun NumberMenu(value: Int, range: IntRange, label: (Int) -> String, onPick: (Int) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        Box(
            Modifier.clip(RoundedCornerShape(10.dp)).background(MaterialTheme.colorScheme.surfaceVariant)
                .clickable(role = Role.DropdownList) { open = true }.padding(horizontal = 12.dp, vertical = 8.dp),
        ) { Text(label(value), fontSize = 16.sp) }
        Menu(open, { open = false }, modifier = Modifier.heightIn(max = 320.dp)) {
            for (n in range) DropdownMenuItem(text = { Text(label(n)) }, onClick = { open = false; onPick(n) })
        }
    }
}

/** "From 1  [-] [+]": a number that goes up and down by one. */
@Composable
internal fun StepperRow(title: String, value: Int, range: IntRange, onChange: (Int) -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(start = 16.dp, end = 8.dp, top = 4.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, fontSize = 16.sp)
        Spacer(Modifier.weight(1f))
        Glyph("\u2212", local.vpnsync.tr("Less"), enabled = value > range.first) { onChange(value - 1) }
        Glyph("+", local.vpnsync.tr("More"), enabled = value < range.last) { onChange(value + 1) }
    }
}

@Composable
private fun Glyph(glyph: String, label: String, enabled: Boolean, onClick: () -> Unit) {
    Box(
        Modifier.size(44.dp).clip(CircleShape).clickable(enabled = enabled, role = Role.Button, onClick = onClick).semantics { contentDescription = label },
        contentAlignment = Alignment.Center,
    ) { Text(glyph, fontSize = 26.sp, color = MaterialTheme.colorScheme.primary.let { if (enabled) it else it.copy(alpha = 0.4f) }) }
}
