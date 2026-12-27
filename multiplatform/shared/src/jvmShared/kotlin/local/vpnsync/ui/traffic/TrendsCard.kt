// Trends (vpn-usage history): what follows from every day the server has kept, for all devices, a person's or one.
// The sums are UsageHistory's; here they are read (ServerLive.readTrends keeps them ten minutes) and drawn:
// a calendar of days, a usual week and the months, in the one violet hue the app has for traffic per day.
// A pointer over a chart, or a finger on it or drawn along it, says the day or month in words.
package local.vpnsync.ui.traffic

import local.vpnsync.ui.remoteSteps
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.PointerEventType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextMeasurer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import local.vpnsync.model.ServerDay
import local.vpnsync.model.UsageHistory
import local.vpnsync.model.byteTicks
import local.vpnsync.model.formatBytes
import local.vpnsync.model.listSep
import local.vpnsync.model.monthName
import local.vpnsync.model.standardOrder
import local.vpnsync.model.weekdayLetter
import local.vpnsync.model.weekdayName
import local.vpnsync.store.ServerLive
import local.vpnsync.tr
import local.vpnsync.ui.Card
import local.vpnsync.ui.LucideIcon
import local.vpnsync.ui.Menu
import local.vpnsync.ui.palette

/** Whose data. */
internal sealed class TrendScope {
    object All : TrendScope()
    data class Person(val name: String) : TrendScope()
    data class Device(val name: String) : TrendScope()
}

/** The calendar's cell and the gap between cells, in dp. */
private const val GAP = 3f
private const val NAMES = 30f

/**
 * On the Traffic tab with a choice of whose; on a device's sheet about that one ([device]).
 */
@Composable
internal fun TrendsCard(live: ServerLive, device: String? = null, modifier: Modifier = Modifier) {
    var picked by remember { mutableStateOf<TrendScope>(TrendScope.All) }
    val people = live.usage?.people?.map { it.name } ?: emptyList()
    val scope: TrendScope = when {
        device != null -> TrendScope.Device(device)
        // (a person whose last device went is gone: no names at all would be everyone's data)
        picked is TrendScope.Person && (picked as TrendScope.Person).name !in people -> TrendScope.All
        else -> picked
    }
    val devices: List<String> = when (val s = scope) {
        TrendScope.All -> emptyList()
        is TrendScope.Device -> listOf(s.name)
        is TrendScope.Person -> (live.usage?.people?.firstOrNull { it.name == s.name }?.devices ?: emptyList()).sorted()
    }
    val monthlyLimit = when (val s = scope) {
        TrendScope.All -> 0L
        is TrendScope.Device -> live.usage?.limits?.get(s.name)?.monthly ?: 0L
        is TrendScope.Person -> live.usage?.personLimits?.get(s.name)?.monthly ?: 0L
    }
    val read = live.trends[devices]
    // once it answers, and again when the connection is back (a reading that was cut off isn't kept)
    LaunchedEffect(live.link == ServerLive.Link.Live, devices) { if (live.link == ServerLive.Link.Live) live.readTrends(devices) }

    Card(modifier) {
        if (device == null) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(tr("Trends"), style = Ty.headline, modifier = Modifier.weight(1f))
                ScopePicker(live, scope, people) { picked = it }
            }
            Gap(12)
        }
        val h = read?.history
        when {
            h != null -> if (h.isEmpty) Secondary(tr("Nothing counted yet. This fills up day by day."), Ty.callout) else TrendsContent(live, h, devices, monthlyLimit)
            read?.error != null -> Secondary(read.error, Ty.callout)
            else -> Box(Modifier.fillMaxWidth().height(160.dp), contentAlignment = Alignment.Center) { Secondary(tr("Reading…"), Ty.callout) }
        }
    }
}

@Composable
private fun ScopePicker(live: ServerLive, scope: TrendScope, people: List<String>, onPick: (TrendScope) -> Unit) {
    var open by remember { mutableStateOf(false) }
    val p = palette
    val label = when (scope) {
        TrendScope.All -> tr("All devices")
        is TrendScope.Person -> scope.name
        is TrendScope.Device -> live.title(scope.name)
    }
    val names = live.allDevices.map { it.name }.sortedWith { a, b -> standardOrder.compare(live.title(a), live.title(b)) }
    Box {
        Row(
            Modifier.clickable(role = Role.DropdownList, onClickLabel = tr("Whose data the trends are about")) { open = true }
                .semantics { contentDescription = tr("Trends of") + ": " + label }.heightIn(min = 36.dp).padding(start = 8.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Text(label, style = Ty.subhead, color = MaterialTheme.colorScheme.primary, maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis, modifier = Modifier.widthIn(max = 180.dp))
            LucideIcon("chevron.down", size = 14.dp, tint = MaterialTheme.colorScheme.primary)
        }
        Menu(open, { open = false }) {
            DropdownMenuItem(text = { Text(tr("All devices"), fontWeight = if (scope == TrendScope.All) FontWeight.SemiBold else null) }, onClick = { open = false; onPick(TrendScope.All) })
            if (people.isNotEmpty()) {
                Text(tr("People"), style = Ty.captionSemi, color = p.secondary, modifier = Modifier.padding(start = 12.dp, top = 8.dp, bottom = 2.dp))
                for (n in people) DropdownMenuItem(
                    text = { Text(n, fontWeight = if (scope == TrendScope.Person(n)) FontWeight.SemiBold else null) },
                    onClick = { open = false; onPick(TrendScope.Person(n)) },
                )
            }
            Text(tr("Devices"), style = Ty.captionSemi, color = p.secondary, modifier = Modifier.padding(start = 12.dp, top = 8.dp, bottom = 2.dp))
            for (n in names) DropdownMenuItem(
                text = { Text(live.title(n), fontWeight = if (scope == TrendScope.Device(n)) FontWeight.SemiBold else null) },
                onClick = { open = false; onPick(TrendScope.Device(n)) },
            )
        }
    }
}

@Composable
private fun TrendsContent(live: ServerLive, h: UsageHistory, devices: List<String>, monthlyLimit: Long) {
    val p = palette
    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.Bottom) {
            Text(formatBytes(h.monthSoFar), style = Ty.title3.copy(fontSize = 26.sp, fontWeight = FontWeight.Bold), modifier = Modifier.alignByBaseline())
            Secondary(tr("this month"), Ty.callout, Modifier.alignByBaseline())
        }
        h.changeText?.let { Text(it, style = Ty.subhead) }
        h.weekText?.let { Secondary(it, Ty.subhead) }
        h.paceText?.let { Secondary(it, Ty.subhead) }
        if (monthlyLimit > 0) h.reachesText(monthlyLimit)?.let { r ->
            Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                LucideIcon("exclamationmark.triangle.fill", size = 14.dp, tint = p.warning, modifier = Modifier.padding(top = 2.dp))
                Text(r, style = Ty.subhead, color = p.warning)
            }
        }
    }
    BoxWithConstraints(Modifier.fillMaxWidth()) {
        val width = maxWidth
        Column(verticalArrangement = Arrangement.spacedBy(16.dp), modifier = Modifier.padding(top = 16.dp)) {
            if (width >= 620.dp && h.week != null) {          // a wide window: the calendar and the week side by side
                Row(horizontalArrangement = Arrangement.spacedBy(24.dp)) {
                    Box(Modifier.weight(1f)) { Heat(h, width - 264.dp) }
                    Box(Modifier.width(240.dp)) { Week(h) }
                }
            } else {
                Heat(h, width)
                if (h.week != null) Week(h)
            }
            if (h.monthly.size > 1) Months(live, h, devices)
        }
    }
}

/** A small chart's name, and what it says now (or where the pointer is). */
@Composable
private fun Caption(title: String, says: String?, second: String? = null) {
    Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(0.dp)) {
            Text(title, style = Ty.subheadSemi, modifier = Modifier.alignByBaseline())
            if (says != null) Secondary(says, Ty.captionSemi.copy(fontWeight = FontWeight.Normal), Modifier.alignByBaseline())
        }
        if (second != null) Secondary(second, Ty.caption)
    }
}

/** Says where a pointer is over it, and where a finger taps or is drawn along it: [at] gets null when it leaves. */
private fun Modifier.touchReader(key: Any, at: (Offset?, Boolean) -> Unit): Modifier =
    pointerInput(key) { detectTapGestures { at(it, true) } }
        .pointerInput(key) { detectHorizontalDragGestures { change, _ -> at(change.position, false) } }
        .pointerInput(key) {
            awaitPointerEventScope {
                while (true) {
                    val e = awaitPointerEvent()
                    val c = e.changes.firstOrNull() ?: continue
                    when (e.type) {
                        PointerEventType.Move, PointerEventType.Enter -> if (!c.pressed) at(c.position, false)
                        PointerEventType.Exit -> at(null, false)
                        else -> {}
                    }
                }
            }
        }

// MARK: the calendar

@Composable
private fun heatColor(level: Int): Color = if (level == 0) MaterialTheme.colorScheme.onSurface.copy(alpha = 0.07f) else palette.daily.copy(alpha = listOf(0.28f, 0.5f, 0.74f, 1f)[level - 1])

/** As many whole weeks as fit, the newest on the right. */
@Composable
private fun Heat(h: UsageHistory, width: Dp) {
    val p = palette
    // (the weekday names grow with the text size)
    val names = NAMES * maxOf(1f, androidx.compose.ui.platform.LocalDensity.current.fontScale)
    val weeks = ((width.value - names + GAP) / 17f).toInt().coerceIn(12, 26)
    val step = minOf(26f, (width.value - names + GAP) / weeks)
    val columns = remember(h, weeks) { h.calendar(weeks) }
    val level = remember(h, weeks) { h.levels(weeks) }
    var day by remember(h) { mutableStateOf<UsageHistory.Day?>(null) }
    val said = day ?: h.days.lastOrNull()
    val density = androidx.compose.ui.platform.LocalDensity.current.density
    val measurer = rememberTextMeasurer()
    val label = TextStyle(fontSize = 10.sp, color = p.secondary)
    val ink = MaterialTheme.colorScheme.onSurface
    val cells = (0 until weeks).map { w -> (0 until 7).map { d -> columns.getOrNull(w)?.getOrNull(d) } }
    val colors = (0..4).map { heatColor(it) }
    val firsts = remember(columns) {
        columns.mapIndexedNotNull { w, c ->
            val first = c.filterNotNull().firstOrNull { it.date.endsWith("-01") }
            if (first != null && w < columns.size - 1) w to monthName(first.date.take(7), short = true) else null
        }
    }
    val all = remember(cells) { cells.flatten().filterNotNull() }
    val value = h.monthly.takeLast(6).joinToString(listSep) { "${monthName(it.month)}: ${formatBytes(it.total)}" }
    Column(
        Modifier.fillMaxWidth().semantics(mergeDescendants = true) { contentDescription = tr("Data used each day of the last half year"); stateDescription = value },
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Caption(tr("Day by day"), said?.let { "${ServerDay.label(it.date)}: ${formatBytes(it.total)}" })
        Canvas(
            Modifier.fillMaxWidth().height((7 * step + 14).dp).remoteSteps(all.size, day?.let { all.indexOf(it) }?.takeIf { it >= 0 }) { day = it?.let { i -> all[i] } }.touchReader(columns) { o, tapped ->
                if (o == null) { day = null; return@touchReader }
                val s = step * density
                val x = o.x - names * density
                val w = (x / s).toInt().coerceIn(0, weeks - 1)
                val d = (o.y / s).toInt().coerceIn(0, 6)
                val at = cells[w][d] ?: return@touchReader
                day = if (tapped && day == at) null else at
            },
        ) {
            val s = step.dp.toPx()
            val cell = s - GAP.dp.toPx()
            for (d in listOf(0, 2, 4)) {
                val r = measurer.measure(weekdayName(d, short = true), label, maxLines = 1, softWrap = false)
                drawText(r, topLeft = Offset(0f, d * s + (cell - r.size.height) / 2))
            }
            for (w in 0 until weeks) for (d in 0 until 7) {
                val at = cells[w][d] ?: continue
                val tl = Offset(names.dp.toPx() + w * s, d * s)
                drawRoundRect(colors[level(at.total)], tl, Size(cell, cell), CornerRadius(3.dp.toPx()))
                if (at == day) drawRoundRect(ink, tl, Size(cell, cell), CornerRadius(3.dp.toPx()), style = Stroke(1.5.dp.toPx()))
            }
            // a month's name under the week its 1st is in
            for ((w, name) in firsts) drawText(measurer.measure(name, label, maxLines = 1, softWrap = false), topLeft = Offset(names.dp.toPx() + w * s, 7 * s + 2.dp.toPx()))
        }
    }
}

// MARK: weekdays and months

/** Bars of one hue with the amounts' round lines behind them; the picked bar strong, the others lighter. */
@Composable
private fun TrendBars(
    values: List<Long>, strong: Int?, names: List<String>, description: String, onAt: ((Int?, Boolean) -> Unit)? = null,
    height: Dp = 130.dp, state: String? = null,
) {
    val p = palette
    val measurer = rememberTextMeasurer()
    val label = TextStyle(fontSize = 11.sp, color = p.secondary, fontFeatureSettings = "tnum")
    val grid = p.secondary.copy(alpha = 0.15f)
    val plotWidth = remember { floatArrayOf(0f) }
    var mod = Modifier.fillMaxWidth().height(height)
    if (onAt != null) mod = mod.remoteSteps(values.size, strong) { onAt(it, false) }.touchReader(values) { o, tapped -> onAt(o?.let { barAt(it.x, plotWidth[0], values.size) }.takeIf { o != null }, tapped) }
    Canvas(mod.semantics { contentDescription = description; if (state != null) stateDescription = state }) {
        val largest = (values.maxOrNull() ?: 0L).toDouble()
        val top = bytesTop(largest)
        val ticks = byteTicks(largest)
        val labels = ticks.map { formatBytes(it.toLong()) }
        val labelW = labels.maxOf { measurer.measure(it, label).size.width }
        val xLabelH = measurer.measure("0", label).size.height.toFloat() + 3.dp.toPx()
        val plot = Rect(0f, 4.dp.toPx(), size.width - labelW - 6.dp.toPx(), size.height - xLabelH)
        plotWidth[0] = plot.width
        fun y(v: Double) = plot.bottom - (v / top * plot.height).toFloat()
        for (t in ticks) drawLine(grid, Offset(plot.left, y(t)), Offset(plot.right, y(t)), strokeWidth = 1f)
        val band = plot.width / values.size
        // not wider than a finger, however few there are
        val w = minOf(band * 0.62f, 30.dp.toPx())
        for (i in values.indices) {
            val hgt = (values[i] / top * plot.height).toFloat()
            val x = plot.left + band * i + (band - w) / 2
            if (hgt > 0f) drawRoundRect(p.daily.copy(alpha = if (i == strong) 1f else 0.5f), Offset(x, plot.bottom - hgt), Size(w, hgt), CornerRadius(4.dp.toPx()))
        }
        for ((i, t) in ticks.withIndex()) {
            val r = measurer.measure(labels[i], label, maxLines = 1)
            drawText(r, topLeft = Offset(size.width - r.size.width, (y(t) - r.size.height / 2f).coerceIn(0f, maxOf(0f, size.height - r.size.height))))
        }
        // names under the bars, as many as don't touch
        var lastEnd = -1e9f
        for (i in values.indices) {
            val r = measurer.measure(names[i], label, maxLines = 1, softWrap = false)
            val cx = plot.left + band * (i + 0.5f)
            val left = (cx - r.size.width / 2f).coerceIn(0f, maxOf(0f, plot.right - r.size.width))
            if (left < lastEnd + 4.dp.toPx()) continue
            drawText(r, topLeft = Offset(left, plot.bottom + 3.dp.toPx()))
            lastEnd = left + r.size.width
        }
    }
}

@Composable
private fun Week(h: UsageHistory) {
    val w = h.week ?: return
    val busiest = h.busiestWeekday
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Caption(tr("A usual week"), null)
        TrendBars(
            w, busiest, (0 until 7).map { weekdayLetter(it) }, tr("What a day of each weekday used on average over the last 12 weeks"),
            state = (0 until 7).joinToString(listSep) { "${weekdayName(it)}: ${formatBytes(w[it])}" },
        )
    }
}

@Composable
private fun Months(live: ServerLive, h: UsageHistory, devices: List<String>) {
    val rows = h.monthly
    var month by remember(h) { mutableStateOf<String?>(null) }
    val shown = month ?: rows.last().month
    val total = rows.firstOrNull { it.month == shown }?.total ?: 0L
    val top = if (devices.size == 1) "" else h.top(shown).take(3).joinToString(listSep) { "${live.title(it.name)} ${formatBytes(it.total)}" }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Caption(tr("Month by month"), "${monthName(shown)}: ${formatBytes(total)}", top.ifEmpty { null })
        TrendBars(
            rows.map { it.total }, rows.indexOfFirst { it.month == shown }, rows.map { monthName(it.month, short = true) }, tr("Month by month"),
            onAt = { i, tapped -> month = if (i == null) null else rows[i].month.let { m -> if (tapped && month == m) null else m } },
            state = rows.joinToString(listSep) { "${monthName(it.month)}: ${formatBytes(it.total)}" },
        )
    }
}
