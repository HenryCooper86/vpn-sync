package local.vpnsync.model

import java.time.DayOfWeek
import java.time.format.DateTimeFormatter
import java.time.format.TextStyle
import java.util.Locale
import kotlin.math.abs
import kotlin.math.floor
import local.vpnsync.Strings
import local.vpnsync.tr

// Trends: every day the server has kept (vpn-usage history: HISTORYAT / DAY / MONTH lines), and what follows from
// them: this month against the last, the busiest weekday, a calendar of the last half year, and where the month is
// heading. The twin of shared/UsageHistory.swift; tests/parity/history.txt holds both to the same answers.

/** A calendar day as a number (days since 1970-01-01), for sums that no time zone or clock change can shift. */
object DayNumber {
    fun of(s: String): Int? {
        val p = s.split("-")
        if (s.toByteArray().size != 10 || p.size != 3) return null
        val y = p[0].toIntOrNull() ?: return null
        val m = p[1].toIntOrNull() ?: return null
        val d = p[2].toIntOrNull() ?: return null
        if (y <= 0 || m !in 1..12 || d < 1 || d > length(y, m)) return null
        return number(y, m, d)
    }

    fun string(n: Int): String { val c = civil(n); return "%04d-%02d-%02d".format(Locale.ROOT, c.y, c.m, c.d) }

    /** 0 = Monday */
    fun weekday(n: Int): Int = ((n + 3) % 7 + 7) % 7

    fun length(y: Int, m: Int): Int =
        if (m == 2) (if (y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)) 29 else 28) else if (m in listOf(4, 6, 9, 11)) 30 else 31

    /** (the years counted from 1 March, so that the leap day is a year's last) */
    fun number(y: Int, m: Int, d: Int): Int {
        val a = if (m > 2) y else y - 1
        val dayOfYear = (153 * (if (m > 2) m - 3 else m + 9) + 2) / 5 + d - 1
        return a * 365 + a / 4 - a / 100 + a / 400 + dayOfYear - 719468
    }

    class Civil(val y: Int, val m: Int, val d: Int)

    fun civil(n: Int): Civil {
        val z = n + 719468
        val era = z / 146097
        val e = z % 146097
        val yoe = (e - e / 1460 + e / 36524 - e / 146096) / 365
        val doy = e - (365 * yoe + yoe / 4 - yoe / 100)
        val mp = (5 * doy + 2) / 153
        val m = if (mp < 10) mp + 3 else mp - 9
        return Civil(era * 400 + yoe + (if (m <= 2) 1 else 0), m, doy - (153 * mp + 2) / 5 + 1)
    }
}

/** Swift's .rounded(): half away from zero (Math.round rounds -0.5 up). */
private fun roundedAway(x: Double): Int = (if (x < 0) -floor(abs(x) + 0.5) else floor(x + 0.5)).toInt()

data class UsageHistory(
    /** On the server's clock, as DayNumber. */
    val today: Int,
    /** From the first day counted to today, without gaps: a day the server was off has nothing. */
    val days: List<Day>,
    /** What each device used each month. */
    val months: List<Share>,
) {
    data class Day(val number: Int, val down: Long = 0, val up: Long = 0) {
        val date: String get() = DayNumber.string(number)
        val total: Long get() = down + up
    }

    data class Share(val month: String, val name: String, val down: Long, val up: Long) {
        val total: Long get() = down + up
    }

    class Change(val percent: Int, val days: Int)

    companion object {
        fun parse(out: String): UsageHistory? {
            var today: Int? = null
            val found = HashMap<Int, Day>()
            val months = mutableListOf<Share>()
            for (line in out.split(Regex("[\n\r\u000B\u000C\u0085  ]")).filter { it.isNotEmpty() }) {
                val f = line.split("\t")
                when (f[0]) {
                    "HISTORYAT" -> today = f.getOrNull(2)?.let { DayNumber.of(it) }
                    "DAY" -> {
                        if (f.size < 4) continue
                        val n = DayNumber.of(f[1]) ?: continue
                        val d = f[2].toLongOrNull() ?: continue
                        val u = f[3].toLongOrNull() ?: continue
                        if (d < 0 || u < 0) continue
                        found[n] = Day(n, d, u)
                    }
                    "MONTH" -> {
                        if (f.size < 5 || f[1].toByteArray().size != 7 || DayNumber.of(f[1] + "-01") == null) continue
                        val d = f[3].toLongOrNull() ?: continue
                        val u = f[4].toLongOrNull() ?: continue
                        if (d < 0 || u < 0) continue
                        months += Share(f[1], f[2], d, u)
                    }
                }
            }
            val now = today ?: return null
            // (a file from a clock that was wrong once: not after today, and not years before)
            val kept = found.filter { it.key <= now && it.key > now - 500 }
            val first = kept.keys.minOrNull() ?: now
            return UsageHistory(now, (first..now).map { kept[it] ?: Day(it) }, months)
        }
    }

    val isEmpty: Boolean get() = days.none { it.total > 0 }

    private fun sum(a: Int, b: Int): Long = if (a > b) 0 else days.filter { it.number in a..b }.sumOf { it.total }
    private val firstOfMonth: Int get() { val c = DayNumber.civil(today); return DayNumber.number(c.y, c.m, 1) }
    private val lastOfMonth: Int get() { val c = DayNumber.civil(today); return firstOfMonth + DayNumber.length(c.y, c.m) - 1 }

    val monthSoFar: Long get() = sum(firstOfMonth, today)

    /**
     * This month against the same days of the last one, whole days only (today isn't over), in percent: -12 is 12%
     * less. null: on the 1st, or when the last month wasn't counted from its start or had nothing.
     */
    val change: Change? get() {
        val first = firstOfMonth
        val whole = today - first
        val c = DayNumber.civil(first - 1)
        val before = DayNumber.number(c.y, c.m, 1)
        val counted = days.firstOrNull()?.number
        if (whole < 1 || counted == null || counted > before) return null
        // (the 30th and 31st after a shorter month: both up to its last day)
        val n = minOf(whole, DayNumber.length(c.y, c.m))
        val then = sum(before, before + n - 1)
        val now = sum(first, first + n - 1)
        if (then <= 0) return null
        return Change(roundedAway((now - then).toDouble() * 100 / then.toDouble()), n)
    }

    /** What a day of each weekday used on average over the last 12 weeks, Monday first. null under two whole weeks. */
    val week: List<Long>? get() {
        val past = days.filter { it.number < today && it.number >= today - 84 }
        if (past.size < 14 || past.none { it.total > 0 }) return null
        return (0 until 7).map { d ->
            val of = past.filter { DayNumber.weekday(it.number) == d }
            if (of.isEmpty()) 0L else of.sumOf { it.total } / of.size
        }
    }

    /** 0 = Monday */
    val busiestWeekday: Int? get() = week?.let { w -> w.indices.maxWithOrNull(compareBy({ w[it] }, { -it })) }

    /** The last [weeks] weeks as columns from Monday to Sunday. null: not counted yet, or still to come. */
    fun calendar(weeks: Int): List<List<Day?>> {
        val start = today - DayNumber.weekday(today) - 7 * (weeks - 1)
        val first = days.firstOrNull()?.number ?: return emptyList()
        return (0 until weeks).map { w ->
            (0 until 7).map { d ->
                val n = start + w * 7 + d
                if (n < first || n > today) null else days[n - first]
            }
        }
    }

    /**
     * How strongly the calendar colors a day: 0 for nothing, then 1 to 4, a quarter of the days that had any each.
     * (By rank: one day of updates wouldn't leave every other day pale.)
     */
    fun levels(weeks: Int): (Long) -> Int {
        val used = calendar(weeks).flatten().mapNotNull { it?.total }.filter { it > 0 }.sorted()
        if (used.isEmpty()) return { 0 }
        val cuts = (1..3).map { used[minOf(it * used.size / 4, used.size - 1)] }
        val varied = used.first() != used.last()
        return { v -> if (v <= 0) 0 else 1 + cuts.count { v >= it && varied } }
    }

    class MonthTotal(val month: String, val total: Long)

    /** The months that have data or lie between ones that do, the newest 12, oldest first. */
    val monthly: List<MonthTotal> get() {
        val by = java.util.TreeMap<String, Long>()
        for (d in days) by[d.date.take(7)] = (by[d.date.take(7)] ?: 0) + d.total
        return by.entries.toList().takeLast(12).map { MonthTotal(it.key, it.value) }
    }

    /** Who used the most in a month. */
    fun top(month: String): List<Share> =
        months.filter { it.month == month && it.total > 0 }.sortedWith(compareBy<Share>({ -it.total }, { it.name }))

    /** A whole day's use of late: the average of the last 7 (at least 3) whole days. null: too little to say. */
    val pace: Long? get() {
        val past = days.filter { it.number < today }.takeLast(7)
        if (past.size < 3) return null
        val p = past.sumOf { it.total } / past.size
        return if (p > 0) p else null
    }

    /** What the month comes to if it goes on like that. */
    val monthAtThisPace: Long? get() {
        val pace = pace ?: return null
        if (lastOfMonth <= today) return null
        return monthSoFar + maxOf(0L, pace - (days.lastOrNull()?.total ?: 0)) + pace * (lastOfMonth - today)
    }

    /** The day this month on which a monthly limit is used up, at this pace. null: not this month (or it is already). */
    fun reaches(limit: Long): String? {
        val pace = pace ?: return null
        if (limit <= 0) return null
        var used = monthSoFar
        if (used >= limit) return null
        used += maxOf(0L, pace - (days.lastOrNull()?.total ?: 0))
        for (n in today..lastOfMonth) {
            if (n > today) used += pace
            if (used >= limit) return DayNumber.string(n)
        }
        return null
    }

    // MARK: in words, the same in both apps

    val changeText: String? get() {
        val c = change ?: return null
        if (c.percent == 0) return tr("The same as in these days last month")
        return if (c.percent > 0) tr("%lld%% more than in the same days last month", c.percent) else tr("%lld%% less than in the same days last month", -c.percent)
    }

    val paceText: String? get() = monthAtThisPace?.let { tr("At this pace about %@ by the end of the month", formatBytes(it)) }

    fun reachesText(limit: Long): String? = reaches(limit)?.let { tr("At this pace its limit is used up around %@", ServerDay.label(it)) }

    val weekText: String? get() {
        val w = week ?: return null
        val b = busiestWeekday ?: return null
        return tr("Busiest: %@, %@ on average", weekdayName(b), formatBytes(w[b]))
    }
}

/** Monday first, in the app's language. */
fun weekdayName(i: Int, short: Boolean = false): String =
    DayOfWeek.of(i % 7 + 1).getDisplayName(if (short) TextStyle.SHORT_STANDALONE else TextStyle.FULL_STANDALONE, formatLocale)

fun weekdayLetter(i: Int): String = DayOfWeek.of(i % 7 + 1).getDisplayName(TextStyle.NARROW_STANDALONE, formatLocale)

/** "December 2026" ("2026年12月"), or with [short] only the month ("Dec", "12月"). */
fun monthName(month: String, short: Boolean = false): String {
    val d = DayNumber.of("$month-15")?.let { DayNumber.civil(it) } ?: return month
    return when {
        Strings.chinese -> if (short) "${d.m}月" else "${d.y}年${d.m}月"
        short -> java.time.Month.of(d.m).getDisplayName(TextStyle.SHORT_STANDALONE, formatLocale)
        else -> DateTimeFormatter.ofPattern("LLLL y", formatLocale).format(java.time.LocalDate.of(d.y, d.m, 15))
    }
}

/**
 * Where a chart of data has its lines: 0 and two or three round amounts up to the largest (100 GB, not 93.13 GB).
 * Twin of shared/Formatting.swift's byteTicks.
 */
fun byteTicks(largest: Double): List<Double> {
    if (largest < 1) return listOf(0.0)
    var unit = 1.0
    while (largest / unit >= 1024 && unit < 1_099_511_627_776.0) unit *= 1024
    val top = largest / unit
    // (above 500 the next round one is a whole unit: 512 MB, 1 GB)
    for (step in listOf(1.0, 2.0, 5.0, 10.0, 20.0, 50.0, 100.0, 200.0, 256.0, 512.0, 1024.0, 2048.0, 5120.0, 10240.0)) {
        if (top / step >= 4) continue
        val n = maxOf(1, (top / step).toInt())
        // (a single line at a third of the height says little: halves below one)
        if (step == 1.0 && top < 1.5) return listOf(0.0, unit / 2, unit)
        return (0..n).map { it * step * unit }
    }
    return listOf(0.0, largest)
}
