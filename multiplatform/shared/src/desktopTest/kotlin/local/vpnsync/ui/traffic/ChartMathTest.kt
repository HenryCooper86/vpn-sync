package local.vpnsync.ui.traffic

import java.time.Instant
import java.time.ZoneId
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue
import local.vpnsync.Strings
import local.vpnsync.model.DayTraffic
import local.vpnsync.model.DeviceUsage
import local.vpnsync.model.HourTraffic
import local.vpnsync.model.UsageState

class ChartMathTest {
    private val mb = 1024.0 * 1024

    @Test fun niceTopRoundsUpInTheBinaryUnit() {
        assertEquals(1024.0, niceBytesTop(0.0))
        assertEquals(1024.0, niceBytesTop(900.0))
        assertEquals(120 * mb, niceBytesTop(108.8 * mb), 1.0)
        assertEquals(100 * mb, niceBytesTop(100 * mb), 1.0)
        assertEquals(5 * 1024 * mb, niceBytesTop(4.2 * 1024 * mb), 1.0)
        assertEquals(60 * mb, niceBytesTop(50.5 * mb), 1.0)
        // never below the data
        for (v in listOf(1500.0, 20_000.0, 3.3 * mb, 777.0 * mb, 12.1 * 1024 * mb)) assertTrue(niceBytesTop(v) >= v, "$v")
        assertEquals(listOf(0.0, 60 * mb, 120 * mb), byteTicks(120 * mb))
    }

    @Test fun timeMarksAreEveryFiveMinutes() {
        val ticks = timeTicks(Instant.parse("2026-12-07T10:02:10Z"), Instant.parse("2026-12-07T10:17:10Z"))
        assertEquals(listOf("10:05", "10:10", "10:15"), ticks.map { it.toString().substring(11, 16) })
        assertEquals(emptyList(), timeTicks(Instant.parse("2026-12-07T10:06:00Z"), Instant.parse("2026-12-07T10:09:00Z")))
        // a mark exactly at the start counts
        assertEquals(1, timeTicks(Instant.parse("2026-12-07T10:05:00Z"), Instant.parse("2026-12-07T10:05:30Z")).size)
    }

    @Test fun positionsAlongTime() {
        val a = Instant.parse("2026-12-07T10:00:00Z")
        val b = a.plusSeconds(100)
        assertEquals(0.0, timeFraction(a, a, b))
        assertEquals(0.5, timeFraction(a.plusSeconds(50), a, b))
        assertEquals(1.0, timeFraction(b.plusSeconds(5), a, b))
        assertEquals(0.5, timeFraction(a, a, a))
    }

    @Test fun scalesNeverCollapse() {
        assertEquals(1.0, speedTop(emptyList(), emptyList()))
        assertEquals(1.0, speedTop(listOf(0.0), listOf(0.5)))
        assertEquals(900.0, speedTop(listOf(100.0, 300.0), listOf(900.0)))
        assertEquals(5.0, retransmitTop(listOf(0.2, 0.4)))
        assertEquals(12.5, retransmitTop(listOf(0.2, 12.5)))
    }

    @Test fun labelsAndTaps() {
        assertEquals(listOf(0, 1, 2), labelledBars(3, 5))
        assertEquals(listOf(0, 6, 12, 18, 24), labelledBars(30, 5))
        assertEquals(emptyList(), labelledBars(0, 5))
        assertTrue(labelledBars(31, 5).size <= 5)
        assertEquals(0, barAt(0f, 300f, 30))
        assertEquals(1, barAt(10.5f, 300f, 30))
        assertEquals(29, barAt(300f, 300f, 30))
        assertNull(barAt(-1f, 300f, 30))
        assertNull(barAt(301f, 300f, 30))
        assertNull(barAt(5f, 0f, 30))
    }

    @Test fun daysAreNamedInTheLanguage() {
        val noon = Instant.parse("2026-12-07T12:00:00Z")
        Strings.language = Strings.Language.English
        assertEquals("Dec 7", dayLabel(noon, ZoneId.of("UTC")))
        Strings.language = Strings.Language.Chinese
        assertEquals("12月7日", dayLabel(noon, ZoneId.of("UTC")))
        Strings.language = Strings.Language.System
    }

    @Test fun csvHasTheIPhonesColumns() {
        val usage = UsageState(
            usage = mapOf("tv" to DeviceUsage(todayDown = 200, todayUp = 0, monthDown = 500, monthUp = 200), "pixel, 8" to DeviceUsage(monthDown = 9000, monthUp = 1000)),
            person = mapOf("tv" to "Sam"),
            hourly = mapOf(21 to HourTraffic(21, 400, 100)),
        )
        val csv = trafficCsv("Tokyo", listOf(DayTraffic("2026-12-07", 5, 6), DayTraffic("2026-12-06", 1000, 500)), usage)
        val lines = csv.split("\n")
        assertEquals("# VPN Sync Traffic Report — Tokyo", lines[0])
        assertEquals("", lines[1])
        assertEquals("# Device Usage (bytes)", lines[2])
        assertEquals("device,person,today_down,today_up,today_total,month_down,month_up,month_total", lines[3])
        // the biggest month first; a comma in a name is quoted
        assertEquals("\"pixel, 8\",,0,0,0,9000,1000,10000", lines[4])
        assertEquals("tv,Sam,200,0,200,500,200,700", lines[5])
        assertTrue("# Hourly Traffic Today (bytes)" in lines)
        assertTrue("hour,down,up,total" in lines)
        assertTrue("21:00,400,100,500" in lines)
        assertTrue("00:00,0,0,0" in lines)
        assertTrue("day,in_bytes,out_bytes,total_bytes" in lines)
        // days oldest first
        assertTrue(csv.indexOf("2026-12-06,1000,500,1500") < csv.indexOf("2026-12-07,5,6,11"))
        assertTrue(csv.endsWith("\n"))
    }

    @Test fun csvWithNothingIsJustTheTitle() {
        assertEquals("# VPN Sync Traffic Report — Oregon\n", trafficCsv("Oregon", emptyList(), null))
    }

    @Test fun csvFileNamesAreSafe() {
        assertEquals("Tokyo Traffic Report.csv", csvFileName("Tokyo"))
        assertEquals("a_b_c Traffic Report.csv", csvFileName("a/b:c"))
        assertEquals("server Traffic Report.csv", csvFileName(" "))
    }
}
