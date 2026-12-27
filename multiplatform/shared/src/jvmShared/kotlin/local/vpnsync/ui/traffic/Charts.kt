// The Traffic tab's charts, drawn on a Canvas the way Swift Charts draws them on the iPhone: smooth lines with
// filled areas, bars, labels at the right edge, faint grid lines.
package local.vpnsync.ui.traffic

import local.vpnsync.ui.remoteSteps
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextMeasurer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import local.vpnsync.model.DayTraffic
import local.vpnsync.model.HourTraffic
import local.vpnsync.model.LinkQualityPoint
import local.vpnsync.model.TrafficPoint
import local.vpnsync.model.byteTicks
import local.vpnsync.model.formatBytes
import local.vpnsync.model.formatRate
import local.vpnsync.model.shortTime
import local.vpnsync.tr
import local.vpnsync.ui.palette
import local.vpnsync.ui.smooth

/** The chart's colours: the grid, the labels. */
private class ChartInk(val grid: Color, val faint: Color, val label: TextStyle)

@Composable
private fun chartInk(): ChartInk {
    val p = palette
    return ChartInk(p.secondary.copy(alpha = 0.15f), p.secondary.copy(alpha = 0.10f), TextStyle(fontSize = 11.sp, color = p.secondary, fontFeatureSettings = "tnum"))
}

/** A label drawn with its right edge at [right] and centred on [y], kept inside 0...[height]. */
private fun DrawScope.labelAtRight(m: TextMeasurer, text: String, style: TextStyle, right: Float, y: Float, height: Float) {
    val r = m.measure(text, style, maxLines = 1)
    drawText(r, topLeft = Offset(right - r.size.width, (y - r.size.height / 2f).coerceIn(0f, maxOf(0f, height - r.size.height))))
}

/** A label centred on [x], kept inside 0...[width], with its top at [y]. */
private fun DrawScope.labelBelow(m: TextMeasurer, text: String, style: TextStyle, x: Float, y: Float, width: Float) {
    val r = m.measure(text, style, maxLines = 1)
    drawText(r, topLeft = Offset((x - r.size.width / 2f).coerceIn(0f, maxOf(0f, width - r.size.width)), y))
}

/** The line through [pts] and, when [baseY] is given, the area between it and that height. */
private fun DrawScope.lineAndArea(pts: List<Offset>, baseY: Float?, color: Color, fill: Float, width: Dp) {
    val line = smooth(pts)
    if (baseY != null && fill > 0f) {
        val area = Path().apply { addPath(line); lineTo(pts.last().x, baseY); lineTo(pts.first().x, baseY); close() }
        drawPath(area, color.copy(alpha = fill))
    }
    drawPath(line, color, style = Stroke(width = width.toPx()))
}

/** Download above the zero line and upload below it, the last 15 minutes, with the rates at the right and the time below. */
@Composable
internal fun SpeedChart(points: List<TrafficPoint>, modifier: Modifier = Modifier, height: Dp = 170.dp) {
    val p = palette
    val ink = chartInk()
    val measurer = rememberTextMeasurer()
    val said = tr("Speed over the last 15 minutes; download above the line, upload below")
    Canvas(modifier.fillMaxWidth().height(height).semantics { contentDescription = said }) {
        if (points.size < 2) return@Canvas
        val top = speedTop(points.map { it.down }, points.map { it.up })
        val labels = listOf(formatRate(top), formatRate(0.0), formatRate(top))
        val labelW = labels.maxOf { measurer.measure(it, ink.label).size.width }
        val xLabelH = measurer.measure("0", ink.label).size.height.toFloat() + 4.dp.toPx()
        val plot = Rect(0f, 2.dp.toPx(), size.width - labelW - 6.dp.toPx(), size.height - xLabelH)
        val mid = plot.center.y
        val first = points.first().time
        val last = points.last().time
        fun x(t: java.time.Instant) = plot.left + timeFraction(t, first, last).toFloat() * plot.width
        // the grid: top, zero, bottom; and a faint line at each time mark
        val ticks = timeTicks(first, last)
        for (t in ticks) drawLine(ink.faint, Offset(x(t), plot.top), Offset(x(t), plot.bottom), strokeWidth = 1f)
        for (y in listOf(plot.top, mid, plot.bottom)) drawLine(ink.grid, Offset(plot.left, y), Offset(plot.right, y), strokeWidth = 1f)
        drawLine(ink.grid.copy(alpha = 0.3f), Offset(plot.left, mid), Offset(plot.right, mid), strokeWidth = 0.5.dp.toPx())
        clipRect(plot.left, plot.top, plot.right + 1f, plot.bottom) {
            lineAndArea(points.map { Offset(x(it.time), (mid - it.down / top * (mid - plot.top)).toFloat()) }, mid, p.download, 0.25f, 2.dp)
            lineAndArea(points.map { Offset(x(it.time), (mid + it.up / top * (plot.bottom - mid)).toFloat()) }, mid, p.upload, 0.25f, 2.dp)
        }
        labelAtRight(measurer, labels[0], ink.label, size.width, plot.top, size.height)
        labelAtRight(measurer, labels[1], ink.label, size.width, mid, size.height)
        labelAtRight(measurer, labels[2], ink.label, size.width, plot.bottom, size.height)
        // time marks, not closer to each other than their own width
        var lastEnd = -1e9f
        for (t in ticks) {
            val r = measurer.measure(shortTime(t), ink.label, maxLines = 1)
            val left = (x(t) - r.size.width / 2f).coerceIn(0f, maxOf(0f, plot.right - r.size.width))
            if (left < lastEnd + 8.dp.toPx()) continue
            drawText(r, topLeft = Offset(left, plot.bottom + 4.dp.toPx()))
            lastEnd = left + r.size.width
        }
    }
}

/** The retransmit percentage over the last 15 minutes: a small line chart with 0 and the top at the right. */
@Composable
internal fun LinkChart(points: List<LinkQualityPoint>, tint: Color, modifier: Modifier = Modifier, height: Dp = 54.dp) {
    val ink = chartInk()
    val measurer = rememberTextMeasurer()
    Canvas(modifier.fillMaxWidth().height(height)) {
        if (points.size < 2) return@Canvas
        val top = retransmitTop(points.map { it.retransmitPct })
        val labels = listOf("${top.toInt()}%", "0%")
        val labelW = labels.maxOf { measurer.measure(it, ink.label).size.width }
        val plot = Rect(0f, 2.dp.toPx(), size.width - labelW - 6.dp.toPx(), size.height - 2.dp.toPx())
        for (y in listOf(plot.top, plot.bottom)) drawLine(ink.grid, Offset(plot.left, y), Offset(plot.right, y), strokeWidth = 1f)
        val first = points.first().time
        val last = points.last().time
        val pts = points.map { Offset(plot.left + timeFraction(it.time, first, last).toFloat() * plot.width, (plot.bottom - it.retransmitPct / top * plot.height).toFloat()) }
        clipRect(plot.left, plot.top - 2.dp.toPx(), plot.right + 1f, plot.bottom + 2.dp.toPx()) { lineAndArea(pts, plot.bottom, tint, 0.18f, 1.5.dp) }
        labelAtRight(measurer, labels[0], ink.label, size.width, plot.top, size.height)
        labelAtRight(measurer, labels[1], ink.label, size.width, plot.bottom, size.height)
    }
}

/** Stacked bars (download below, upload on top) with the byte scale at the right. */
private fun DrawScope.bars(
    plot: Rect, n: Int, top: Double, down: (Int) -> Long, up: (Int) -> Long, alpha: (Int) -> Float,
    downColor: Color, upColor: Color, gap: Float, corner: Float,
) {
    val band = plot.width / n
    val w = maxOf(band - gap, 1f)
    for (i in 0 until n) {
        val x = plot.left + band * i + (band - w) / 2
        val dh = (down(i) / top * plot.height).toFloat()
        val uh = (up(i) / top * plot.height).toFloat()
        if (dh > 0f) drawRect(downColor.copy(alpha = alpha(i)), Offset(x, plot.bottom - dh), Size(w, dh))
        if (uh > 0f) drawRoundRect(upColor.copy(alpha = alpha(i)), Offset(x, plot.bottom - dh - uh), Size(w, uh), CornerRadius(corner))
    }
}

/** Today's traffic by clock hour, 00 to 23, download and upload stacked. */
@Composable
internal fun HourChart(hours: List<HourTraffic>, modifier: Modifier = Modifier, height: Dp = 110.dp) {
    val p = palette
    val ink = chartInk()
    val measurer = rememberTextMeasurer()
    Canvas(modifier.fillMaxWidth().height(height)) {
        val largest = hours.maxOfOrNull { it.total }?.toDouble() ?: 0.0
        val top = bytesTop(largest)
        val ticks = byteTicks(largest)
        val labels = ticks.map { formatBytes(it.toLong()) }
        val labelW = labels.maxOf { measurer.measure(it, ink.label).size.width }
        val xLabelH = measurer.measure("0", ink.label).size.height.toFloat() + 3.dp.toPx()
        val plot = Rect(0f, 4.dp.toPx(), size.width - labelW - 6.dp.toPx(), size.height - xLabelH)
        for (t in ticks) drawLine(ink.grid, Offset(plot.left, plot.bottom - (t / top * plot.height).toFloat()), Offset(plot.right, plot.bottom - (t / top * plot.height).toFloat()), strokeWidth = 1f)
        bars(plot, hours.size, top, { hours[it].down }, { hours[it].up }, { 0.85f }, p.download, p.upload, gap = 3.dp.toPx(), corner = 2.dp.toPx())
        for ((i, t) in ticks.withIndex()) labelAtRight(measurer, labels[i], ink.label, size.width, plot.bottom - (t / top * plot.height).toFloat(), size.height)
        for (h in hourLabels) {
            if (h >= hours.size) continue
            labelBelow(measurer, "%02d".format(hours[h].hour), ink.label, plot.left + plot.width * (h + 0.5f) / hours.size, plot.bottom + 3.dp.toPx(), plot.right)
        }
    }
}

/** The server's traffic per day (in below, out on top), a tap picks a day, an optional dashed line for the daily pace. */
@Composable
internal fun DayChart(
    days: List<DayTraffic>, picked: Int?, pace: Double?, onPick: (Int?) -> Unit,
    modifier: Modifier = Modifier, height: Dp = 140.dp,
) {
    val p = palette
    val ink = chartInk()
    val measurer = rememberTextMeasurer()
    // the plot's width is known only while drawing; a tap uses the one the last draw saw
    val plotWidth = remember { floatArrayOf(0f) }
    Canvas(
        modifier.fillMaxWidth().height(height).remoteSteps(days.size, picked, onPick).pointerInput(days.size) {
            detectTapGestures { o ->
                val i = barAt(o.x, plotWidth[0], days.size)
                onPick(if (i == null || i == picked) null else i)
            }
        }.semantics { contentDescription = tr("Server traffic per day") }
    ) {
        if (days.isEmpty()) return@Canvas
        val largest = maxOf(days.maxOf { it.total }.toDouble(), pace ?: 0.0)
        val top = bytesTop(largest)
        val ticks = byteTicks(largest)
        val labels = ticks.map { formatBytes(it.toLong()) }
        val labelW = labels.maxOf { measurer.measure(it, ink.label).size.width }
        val xLabelH = measurer.measure("0", ink.label).size.height.toFloat() + 3.dp.toPx()
        val plot = Rect(0f, 4.dp.toPx(), size.width - labelW - 6.dp.toPx(), size.height - xLabelH)
        plotWidth[0] = plot.width
        fun y(v: Double) = plot.bottom - (v / top * plot.height).toFloat()
        for (t in ticks) drawLine(ink.grid, Offset(plot.left, y(t)), Offset(plot.right, y(t)), strokeWidth = 1f)
        bars(plot, days.size, top, { days[it].rx }, { days[it].tx }, { if (picked == null || picked == it) 0.9f else 0.4f },
            p.download, p.upload, gap = if (days.size > 20) 2.dp.toPx() else 4.dp.toPx(), corner = 3.dp.toPx())
        if (pace != null && pace > 0) {
            drawLine(p.secondary.copy(alpha = 0.65f), Offset(plot.left, y(pace)), Offset(plot.right, y(pace)),
                strokeWidth = 1.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 3.dp.toPx())))
        }
        for ((i, t) in ticks.withIndex()) labelAtRight(measurer, labels[i], ink.label, size.width, y(t), size.height)
        // a few days' names under the bars, not closer than their own width
        var lastEnd = -1e9f
        for (i in labelledBars(days.size, 5)) {
            val r = measurer.measure(dayLabel(days[i].date), ink.label, maxLines = 1)
            val cx = plot.left + plot.width * (i + 0.5f) / days.size
            val left = (cx - r.size.width / 2f).coerceIn(0f, maxOf(0f, plot.right - r.size.width))
            if (left < lastEnd + 6.dp.toPx()) continue
            drawText(r, topLeft = Offset(left, plot.bottom + 3.dp.toPx()))
            lastEnd = left + r.size.width
        }
    }
}
