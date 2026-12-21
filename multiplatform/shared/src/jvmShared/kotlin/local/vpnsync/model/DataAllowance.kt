package local.vpnsync.model

import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Locale
import local.vpnsync.tr

// A plan's monthly data allowance, per UTC calendar month. On Lightsail data in and out both count against it
// (only data out over it is billed); on Hetzner, Vultr, Tencent and Alibaba only data out counts (outOnly).

data class DataAllowance(
    val allowanceGB: Double,
    val inBytes: Long,
    val outBytes: Long,
    /** Bytes an hour over the last 7 days (or since the month began). */
    val rate: Long,
    val monthEnd: Instant,
    val updated: Instant = Instant.now(),
    /** Only data out counts (Hetzner, Vultr, Tencent, Alibaba: vpn-sync cloud allowance says COUNTS=out). */
    val outOnly: Boolean = false,
) {
    val used: Long get() = if (outOnly) outBytes else inBytes + outBytes
    val allowanceBytes: Double get() = allowanceGB * gib
    /** Even daily pace across the UTC billing month (bytes/day). */
    val dailyBudget: Double get() {
        val (start, end) = month(updated)
        val days = maxOf(end.secondsSince(start) / 86400, 1.0)
        return allowanceBytes / days
    }
    /** Where the month ends up at the current rate. */
    val projected: Long get() = used + (rate.toDouble() * maxOf(monthEnd.secondsSince(updated), 0.0) / 3600).toLong()
    val fraction: Double get() = if (allowanceBytes > 0) used.toDouble() / allowanceBytes else 0.0
    val projectedFraction: Double get() = if (allowanceBytes > 0) projected.toDouble() / allowanceBytes else 0.0

    /** Normalized bar segments (0...1) for rendering usage and projection against the allowance. */
    data class BarMetrics(
        val scale: Double,
        val usedFraction: Double,
        val inFraction: Double,
        val outFraction: Double,
        val projectedFraction: Double,
    )

    val barMetrics: BarMetrics get() {
        val scale = maxOf(1.0, projectedFraction, fraction)
        val denom = allowanceBytes * scale
        if (!(denom > 0)) return BarMetrics(1.0, 0.0, 0.0, 0.0, 0.0)
        return BarMetrics(
            scale,
            maxOf(0.0, fraction / scale),
            maxOf(0.0, inBytes.toDouble() / denom),
            maxOf(0.0, outBytes.toDouble() / denom),
            maxOf(0.0, projectedFraction / scale))
    }

    enum class Level { fine, heading, over }
    /** over: past the allowance; heading: on course to pass 90% of it by the month's end. */
    val level: Level get() = if (fraction >= 1) Level.over else if (projectedFraction >= 0.9) Level.heading else Level.fine

    val allowanceText: String get() = formatBytes(allowanceBytes.toLong())
    /** "Dec 1" (in UTC, matching the server's billing month) */
    val endText: String get() = DateTimeFormatter.ofPattern("MMM d", formatLocale).withZone(ZoneOffset.UTC).format(monthEnd)

    val summary: String get() {
        val pct = Math.round(fraction * 100).toInt()
        val head = tr("%@ of %@ used this month (%lld%%).", formatBytes(used), allowanceText, pct)
        return when (level) {
            Level.over -> sentences(head, tr("Data out over the allowance is billed per GB until %@.", endText))
            else -> sentences(head, tr("At this rate about %@ by %@.", formatBytes(projected), endText))
        }
    }

    /** The month this allowance is for, "2026-11" (alerts are once a month): the one that ends at [monthEnd], also when the answer only came after that. */
    val monthKey: String get() {
        val d = monthEnd.minusSeconds(1).atZone(ZoneOffset.UTC)
        return "%04d-%02d".format(Locale.ROOT, d.year, d.monthValue)
    }

    companion object {
        const val gib = 1_073_741_824.0

        /** From `vpn-sync aws allowance` or `vpn-sync cloud allowance` (key=value lines). */
        fun fromKv(kv: Map<String, String>, now: Instant = Instant.now()): DataAllowance? {
            val gb = kv["ALLOWANCE_GB"]?.let { swiftDouble(it) }
            if (gb == null || !(gb > 0)) return null
            val i = kv["IN"]?.toLongOrNull() ?: return null
            val o = kv["OUT"]?.toLongOrNull() ?: return null
            val r = kv["RATE"]?.toLongOrNull() ?: return null
            val end = kv["MONTH_END"]?.let { swiftDouble(it) } ?: return null
            return DataAllowance(gb, i, o, r, instantOf(end), now, kv["COUNTS"] == "out")
        }

        /** The UTC calendar month around `now`. */
        fun month(now: Instant = Instant.now()): Pair<Instant, Instant> {
            val start = now.atZone(ZoneOffset.UTC).toLocalDate().withDayOfMonth(1).atStartOfDay(ZoneOffset.UTC)
            return Pair(start.toInstant(), start.plusMonths(1).toInstant())
        }

        /** From hourly sums of data in and out (Lightsail's NetworkIn and NetworkOut). */
        fun from(allowanceGB: Double, inPoints: List<Pair<Instant, Double>>, outPoints: List<Pair<Instant, Double>>,
                 now: Instant = Instant.now()): DataAllowance {
            val (start, end) = month(now)
            val since = maxOf(start, now.plusSeconds(-7 * 86400.0))
            val recent = (inPoints + outPoints).filter { it.first >= since }.fold(0.0) { a, p -> a + p.second }
            val hours = maxOf(now.secondsSince(since) / 3600, 1.0)
            return DataAllowance(allowanceGB, inPoints.fold(0.0) { a, p -> a + p.second }.toLong(),
                outPoints.fold(0.0) { a, p -> a + p.second }.toLong(), (recent / hours).toLong(), end, now)
        }
    }
}
