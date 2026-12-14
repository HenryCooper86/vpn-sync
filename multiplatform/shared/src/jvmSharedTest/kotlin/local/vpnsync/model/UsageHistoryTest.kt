package local.vpnsync.model

import kotlin.math.pow
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** The Swift tests' trends(): tests/parity/history.txt gives the answers in history-expected.txt, and the edges. */
class UsageHistoryTest : ModelTest() {
    private val gib = 1_073_741_824L

    /** The lines the Swift side writes (trends() in tests/test_shared.swift). */
    private fun lines(h: UsageHistory): List<String> {
        val got = mutableListOf(
            "days ${h.days.size} ${h.days[0].date} ${h.days.last().date}", "month ${h.monthSoFar}",
            "change ${h.change?.let { "${it.percent} ${it.days}" } ?: "-"}",
            "week ${(h.week ?: emptyList()).joinToString(" ")} busiest ${h.busiestWeekday ?: -1}",
            "pace ${h.pace ?: -1} ${h.monthAtThisPace ?: -1}",
            "reaches " + listOf(30L, 40L, 60L, 100L).joinToString(" ") { h.reaches(it shl 30) ?: "-" },
        )
        for (m in h.monthly) got += "monthly ${m.month} ${m.total} " + h.top(m.month).joinToString(",") { "${it.name}=${it.total}" }
        val level = h.levels(26)
        for (w in h.calendar(26)) got += "week " + w.joinToString("") { d -> d?.let { level(it.total).toString() } ?: "." }
        return got
    }

    @Test fun agreesWithTheSwiftSide() {
        val h = UsageHistory.parse(parity("history.txt").readText())
        assertNotNull(h)
        assertEquals(parity("history-expected.txt").readText().split("\n").filter { it.isNotEmpty() }, lines(h))
    }

    private fun made(today: String, from: String, each: (Int) -> Long): UsageHistory {
        val a = DayNumber.of(from)!!
        val b = DayNumber.of(today)!!
        return UsageHistory.parse("HISTORYAT\t1\t$today\n" + (a..b).joinToString("\n") { "DAY\t${DayNumber.string(it)}\t${each(it)}\t0" })!!
    }

    @Test fun days() {
        for (s in listOf("1970-01-01", "2000-02-29", "2026-12-31", "2100-02-28")) check("DayNumber $s", DayNumber.of(s)?.let { DayNumber.string(it) }, s)
        check("a Thursday", listOf(DayNumber.of("1970-01-01")!!, DayNumber.weekday(0), DayNumber.weekday(DayNumber.of("2026-12-14")!!)), listOf(0, 3, 0))
        check("what isn't a day", listOf("2026-02-29", "2100-02-29", "2026-13-01", "2026-1-01", "x", "2026-12-00").mapNotNull { DayNumber.of(it) }, emptyList())
    }

    @Test fun edges() {
        check("no history yet", UsageHistory.parse("HISTORYAT\t1\t2026-12-14\n")!!.isEmpty, true)
        check("not a history", UsageHistory.parse("vpn-usage: usage") == null, true)
        check("nothing to compare on the 1st", made("2026-12-01", "2026-10-01") { 100 }.change == null, true)
        check("nor with a month that wasn't counted from its start", made("2026-12-14", "2026-11-02") { 100 }.change == null, true)
        val march = made("2026-03-31", "2026-02-01") { 100 }          // 30 whole days against February's 28
        check("against a shorter month", march.change?.let { listOf(it.percent, it.days) }, listOf(0, 28))
        val steady = made("2026-12-14", "2026-12-01") { if (it == DayNumber.of("2026-12-14")!!) 40 else 100 }
        check("at this pace: today fills up first", steady.monthAtThisPace, 3100L)
        check("a limit's day", listOf(steady.reaches(1400), steady.reaches(1401), steady.reaches(3100), steady.reaches(3101), steady.reaches(1340)),
            listOf("2026-12-14", "2026-12-15", "2026-12-31", null, null))
        check("too little to say", made("2026-12-14", "2026-12-12") { 100 }.pace == null, true)
        val even = made("2026-12-14", "2026-12-01") { 100 }
        check("every day the same is one shade", even.days.map { even.levels(26)(it.total) }.toSet(), setOf(1))
        check("change in words", made("2026-12-14", "2026-11-01") { if (it < DayNumber.of("2026-12-01")!!) 100 else 88 }.changeText, "12% less than in the same days last month")
        check("Monday first", listOf(weekdayName(0), weekdayName(6)), listOf("Monday", "Sunday"))
    }

    /** Swift rounds half away from zero: -12.5 is -13, 12.5 is 13. */
    @Test fun roundsAwayFromZero() {
        // last month 800 a day for 13 days, this one 700 / 900: -12.5% / +12.5%
        fun run(now: Long) = made("2026-12-14", "2026-11-01") { if (it < DayNumber.of("2026-12-01")!!) 800 else now }
        check("down", run(700).change?.percent, -13)
        check("up", run(900).change?.percent, 13)
    }

    @Test fun ticksAreRound() {
        val g = gib.toDouble()
        check("round lines on a chart of data", listOf(byteTicks(0.0), byteTicks(350 * g).map { it / g }, byteTicks(13.2 * g).map { it / g }, byteTicks(1.2 * g).map { it / g }, byteTicks(900 * g).map { it / g }),
            listOf(listOf(0.0), listOf(0.0, 100.0, 200.0, 300.0), listOf(0.0, 5.0, 10.0), listOf(0.0, 0.5, 1.0), listOf(0.0, 256.0, 512.0, 768.0)))
        var e = 1.0
        while (e < 60) {
            val t = byteTicks(2.0.pow(e))
            assertTrue(t.size in 2..4 && t.last() <= 2.0.pow(e) * 2, "ticks at 2^$e: $t")
            e += 0.37
        }
    }

    @Test fun theDemoHasAHalfYearWithBusyWeekends() {
        val now = java.time.Instant.parse("2026-12-14T10:00:00Z")
        val h = UsageHistory.parse(DemoData.history("Tokyo", now = now).joinToString("\n"))
        assertNotNull(h)
        check("days", h.days.size, 206)
        check("the weekend is busiest", h.busiestWeekday, 5)
        assertTrue(h.monthly.size >= 7 && !h.isEmpty && h.pace != null)
        // one device: its own share
        val one = UsageHistory.parse(DemoData.history("Tokyo", listOf("macbook-pro"), now).joinToString("\n"))!!
        assertTrue(one.monthSoFar < h.monthSoFar && one.monthSoFar > 0)
        check("who used the most", h.top(h.monthly.last().month).first().name, "living-room-tv")
    }

    @Test fun demoServersAnswerHistoryAndKeepTheirMessage() {
        DemoAnswers.reset()
        val r = DemoAnswers.run("Tokyo", "sudo -n /usr/local/sbin/vpn-usage history 'macbook-pro'")
        check("history", UsageHistory.parse(r.text)?.days?.size, 206)
        DemoAnswers.run("Tokyo", "/usr/local/sbin/vpn-sub notice set --days 3", java.time.Instant.parse("2026-12-14T10:00:00Z"), "Back\nat noon".toByteArray())
        DemoAnswers.run("Tokyo", "/usr/local/sbin/vpn-sub contact t.me/x")
        val n = PageNotice.parse(DemoAnswers.run("Tokyo", "/usr/local/sbin/vpn-sub notice").text)
        check("message", n.text, "Back\nat noon")
        check("until", n.until?.epochSecond, java.time.Instant.parse("2026-12-17T10:00:00Z").epochSecond)
        check("contact", n.contact, "t.me/x")
        check("its own page", Subscription.page(DemoAnswers.run("Tokyo", "/usr/local/sbin/vpn-sub page 'ipad'").text)?.startsWith("https://198.51.100.24:8446/u/"), true)
        DemoAnswers.reset()
    }
}
