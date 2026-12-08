// The chart maths and the CSV, apart from the drawing so they can be tested: scales, ticks, which days get a label,
// which bar a tap is on, and the traffic report's text (shared/UsageModel.swift's TrafficExport.csv).
package local.vpnsync.ui.traffic

import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.floor
import kotlin.math.log10
import kotlin.math.pow
import local.vpnsync.Strings
import local.vpnsync.model.DayTraffic
import local.vpnsync.model.UsageState
import local.vpnsync.model.formatLocale

private val niceSteps = listOf(1.0, 1.2, 1.6, 2.0, 3.0, 4.0, 5.0, 6.0, 8.0, 10.0)

/**
 * The top of a bytes axis: [max] rounded up to a round number of its binary unit (108.8 MB -> 120 MB), so the
 * labels at 0, half and the top read well ("60 MB", "120 MB"). At least 1 KB.
 */
internal fun niceBytesTop(max: Double): Double {
    if (max <= 1024.0) return 1024.0
    var unit = 1.0
    while (max / unit >= 1024.0) unit *= 1024.0
    val m = max / unit
    val e = 10.0.pow(floor(log10(m)))
    val f = m / e
    val step = niceSteps.firstOrNull { it >= f - 1e-9 } ?: 10.0
    return step * e * unit
}

/** The values of the axis labels of a bytes chart: 0, half, top. */
internal fun byteTicks(top: Double): List<Double> = listOf(0.0, top / 2, top)

/** The 5-minute marks (or [stepMinutes]) inside a stretch of time, as the speed chart's x axis has them. */
internal fun timeTicks(first: Instant, last: Instant, stepMinutes: Int = 5): List<Instant> {
    val step = stepMinutes * 60L
    var t = (first.epochSecond + step - 1) / step * step
    val out = mutableListOf<Instant>()
    while (t <= last.epochSecond) { out += Instant.ofEpochSecond(t); t += step }
    return out
}

/** Where [t] is along [first]...[last] as 0...1 (a single point is in the middle). */
internal fun timeFraction(t: Instant, first: Instant, last: Instant): Double {
    val span = last.toEpochMilli() - first.toEpochMilli()
    if (span <= 0) return 0.5
    return ((t.toEpochMilli() - first.toEpochMilli()).toDouble() / span).coerceIn(0.0, 1.0)
}

/** The top of the speed chart: the fastest of either direction, at least 1 B/s. */
internal fun speedTop(downs: List<Double>, ups: List<Double>): Double = maxOf((downs + ups).maxOrNull() ?: 1.0, 1.0)

/** The top of the link quality chart: the worst retransmit percentage, at least 5. */
internal fun retransmitTop(pcts: List<Double>): Double = maxOf(pcts.maxOrNull() ?: 1.0, 5.0)

/** Which bars of [n] get a label, at most [most] of them, evenly spaced and always the first. */
internal fun labelledBars(n: Int, most: Int): List<Int> {
    if (n <= 0) return emptyList()
    if (n <= most) return (0 until n).toList()
    val every = (n + most - 1) / most
    return (0 until n step every).toList()
}

/** The bar a tap at [x] of a plot [width] wide is on, of [n] equal bars, or null outside them. */
internal fun barAt(x: Float, width: Float, n: Int): Int? {
    if (n <= 0 || width <= 0f || x < 0f || x > width) return null
    return minOf((x / width * n).toInt(), n - 1)
}

/** Which hours of the day get a label under the hourly chart. */
internal val hourLabels = listOf(0, 6, 12, 18, 23)

/** "Dec 7" ("12月7日"): a day as the traffic chart says it. */
internal fun dayLabel(t: Instant, zone: ZoneId = ZoneId.systemDefault()): String =
    if (Strings.chinese) DateTimeFormatter.ofPattern("M月d日", Locale.CHINA).format(t.atZone(zone))
    else DateTimeFormatter.ofPattern("MMM d", if (formatLocale.language == "zh") Locale.US else formatLocale).format(t.atZone(zone))

private fun csvEscape(s: String): String =
    if (s.contains(',') || s.contains('"') || s.contains('\n')) "\"" + s.replace("\"", "\"\"") + "\"" else s

/** The Share CSV: device usage, today's hours and the server's days, as the iPhone writes it. */
fun trafficCsv(server: String, days: List<DayTraffic>, usage: UsageState?): String {
    val lines = mutableListOf("# VPN Sync Traffic Report — $server")
    if (usage != null && usage.usage.isNotEmpty()) {
        lines += ""
        lines += "# Device Usage (bytes)"
        lines += "device,person,today_down,today_up,today_total,month_down,month_up,month_total"
        for ((name, du) in usage.usage.entries.sortedByDescending { it.value.month }) {
            val person = usage.person[name] ?: ""
            lines += "${csvEscape(name)},${csvEscape(person)},${du.todayDown},${du.todayUp},${du.today},${du.monthDown},${du.monthUp},${du.month}"
        }
    }
    if (usage != null && usage.hourly.isNotEmpty()) {
        lines += ""
        lines += "# Hourly Traffic Today (bytes)"
        lines += "hour,down,up,total"
        for (h in usage.hourlySeries) lines += "${h.label},${h.down},${h.up},${h.total}"
    }
    if (days.isNotEmpty()) {
        lines += ""
        lines += "# Server Traffic Per Day (bytes)"
        lines += "day,in_bytes,out_bytes,total_bytes"
        for (d in days.sortedBy { it.day }) lines += "${d.day},${d.rx},${d.tx},${d.total}"
    }
    return lines.joinToString("\n") + "\n"
}

/** A file name for the CSV: the server's name without what a file system dislikes. */
internal fun csvFileName(server: String): String =
    server.map { if (it in "/\\:*?\"<>|" || it.code < 32) '_' else it }.joinToString("").trim().ifEmpty { "server" } + " Traffic Report.csv"
