package local.vpnsync.model

import java.time.Instant
import local.vpnsync.tr

// What the 24-hour report's badges, rows and timeline show. Each app draws it: ReportMark has its
// icon and colour there.

/** How a verdict or an issue is marked. */
enum class ReportMark {
    good, warning, problem, paused, unused, info;

    /** Said for the icon next to an issue, whose text doesn't say how bad it is. */
    val spoken: String? get() = when (this) {
        problem -> tr("Problem")
        warning -> tr("Warning")
        else -> null
    }
}

val ReportVerdict.mark: ReportMark get() = when (this) {
    ReportVerdict.good -> ReportMark.good
    ReportVerdict.unstable -> ReportMark.warning
    ReportVerdict.problem -> ReportMark.problem
    ReportVerdict.paused -> ReportMark.paused
    ReportVerdict.unused -> ReportMark.unused
}

val ReportIssue.mark: ReportMark get() = when (level) {
    ReportIssue.Level.bad -> ReportMark.problem
    ReportIssue.Level.warn -> ReportMark.warning
    ReportIssue.Level.info -> ReportMark.info
}

/** "running, restarted once, down for 2 min" */
val ServiceReport.text: String get() {
    val t = mutableListOf(
        if (state == "active") tr("running") else if (state == "failed") tr("failed")
        else if (state == "inactive") tr("not running") else tr("not known"))
    if (restarts > 0) t.add(tr("restarted %@", reportTimes(restarts)))
    if (failures > 0) t.add(tr("failed %@", reportTimes(failures)))
    if (down > 0) t.add(tr("down for %@", reportSpan(down)))
    return t.joinToString(clauseSep)
}

/** "9:41 – 10:05", "9:41 to now" */
val ReportSegment.times: String get() {
    val a = shortTime(start)
    return if (isOpen) tr("%@ to now", a) else "$a – ${shortTime(end)}"
}

/** A stretch of the bar: where it starts and how wide it is. */
data class Span(val x: Double, val width: Double)

/** Where the report's times are on a bar of some width. */
data class TimelineScale(val from: Instant, val to: Instant, val width: Double) {
    fun x(d: Instant): Double =
        width * minOf(1.0, maxOf(0.0, d.secondsSince(from) / maxOf(1.0, to.secondsSince(from))))

    /** A stretch of it, never too narrow to see. */
    fun span(a: Instant, b: Instant, atLeast: Double): Span = Span(x(a), maxOf(atLeast, x(b) - x(a)))
    fun span(s: ReportSegment): Span = span(s.start, s.end, 2.0)
    fun span(b: BlockedPeriod): Span = span(b.from, b.to, 4.0)

    companion object {
        /** The times under the bar. */
        fun axis(from: Instant, to: Instant): List<String> =
            (0 until 5).map { shortTime(from.plusSeconds(to.secondsSince(from) * it.toDouble() / 4)) }
        /** A run of short connections is drawn paler. */
        fun opacity(s: ReportSegment): Double = if (s.count > 1) 0.45 else 1.0
    }
}
