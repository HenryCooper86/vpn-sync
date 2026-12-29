package local.vpnsync.model

import java.time.Instant
import java.util.TimeZone
import kotlin.test.Test
import local.vpnsync.tr

/** Ports of the usage, limit, last-day, people, cap and hours tests in tests/test_shared.swift. */
class UsageModelTest : ModelTest() {
    @Test fun expiry() = inZones {
        // the server's report, with a last day
        val text = "USAGEAT\t1764500000\t2026-11-30\nUSAGE\ttv\t1\t2\t3\t4\nLIMIT\ttv\t10\t0\tpause\nPAUSED\tguest\texpired\t2026-11-30\nEXPIRY\tguest\t2026-11-29\nEXPIRY\ttv\t2026-12-31\nSOMETHING\tnew\n"
        val u = UsageState.parse(text)!!
        check("expiry is read", u.expiry, mapOf("guest" to "2026-11-29", "tv" to "2026-12-31"))
        check("a device without one", u.expiryNote("pc") == null, true)
        check("expired is marked", u.expiryNote("guest")!!.soon, true)
        check("far away isn't soon", u.expiryNote("tv")!!.soon, false)
        var v = u.copy()
        v.expiry = v.expiry + ("tv" to "2026-11-30"); check("the last day itself", v.expiryNote("tv")!!.text, "last day today")
        v.expiry = v.expiry + ("tv" to "2026-12-03"); check("3 days is soon", v.expiryNote("tv")!!.soon, true)
        v.expiry = v.expiry + ("tv" to "2026-12-04"); check("4 isn't", v.expiryNote("tv")!!.soon, false)
        v.expiry = v.expiry + ("tv" to "soon"); check("a broken date is no date", v.expiryNote("tv") == null, true)
        check("an older server's report", UsageState.parse("USAGEAT\t1\t2026-11-30\n")!!.expiry.isEmpty(), true)
        check("an overage pause is not 'by you'", PauseInfo("overage", "2026-12-01").label != PauseInfo("manual", "2026-12-01").label, true)

        // days, also where a clock change skips midnight
        check("days between", ServerDay.days("2026-11-30", "2026-12-31"), 31)
        check("backwards", ServerDay.days("2026-12-01", "2026-11-30"), -1)
        check("round trip", ServerDay.string(ServerDay.date("2026-09-06")!!), "2026-09-06")
        check("not a day", ServerDay.date("2026-9-6") == null, true)
        check("ServerDay rejects rolled-over date", ServerDay.date("2026-02-31") == null, true)
        // Santiago's clocks skip midnight at the start of summer time, and Kiritimati once skipped a whole day
        check("across a clock change", ServerDay.days("2026-09-05", "2026-09-07"), 2)
        check("the label is the day", ServerDay.label("2026-12-31"), "Dec 31, 2026")
        check("and a bad one is itself", ServerDay.label("x"), "x")
        v = v.copy()
    }

    @Test fun events() = inZones {
        fun kinds(a: UsageState, b: UsageState): List<String> = UsageEvent.changes(a, b).map { "${it.device} ${it.text}" }
        val a = UsageState(day = "2026-11-30")
        val b = a.copy(expiry = mapOf("tv" to "2026-12-31"))
        check("a last day was set", kinds(a, b).size, 1); check("and removed", kinds(b, a), listOf("tv has no last day now"))
        val c = b.copy(expiry = mapOf("tv" to "2026-11-29"), paused = mapOf("tv" to PauseInfo("expired", "2026-11-30")))
        check("it expired", kinds(b, c).contains("tv expired and was paused"), true)
        check("and came back", kinds(c, b).contains("tv has internet again"), true)
        val d = b.copy(paused = mapOf("tv" to PauseInfo("daily", "2026-11-30")))
        val e = d.copy(expiry = mapOf("tv" to "2026-11-29"), paused = mapOf("tv" to PauseInfo("expired", "2026-11-30")))
        check("from a limit to expired", kinds(d, e).contains("tv expired and was paused"), true)
    }

    @Test fun limitEvents() {
        val gb = 1_073_741_824L
        val a = UsageState(day = "2026-11-30", limits = mapOf("tv" to UsageLimit(daily = gb, pauses = false)), usage = mapOf("tv" to DeviceUsage(todayDown = gb / 2)))
        val warn = a.copy(usage = mapOf("tv" to DeviceUsage(todayDown = gb * 7 / 8)))
        check("nearing the limit", UsageEvent.changes(a, warn).map { it.text }, listOf("used 87% of its daily limit"))
        check("with what is used", UsageEvent.changes(a, warn)[0].detail, "896 MB of 1 GB today")
        val over = warn.copy(usage = mapOf("tv" to DeviceUsage(todayDown = gb)))
        check("reaching an alert-only limit", UsageEvent.changes(warn, over).map { it.text }, listOf("reached its daily limit"))
        val pausing = over.copy(limits = mapOf("tv" to UsageLimit(daily = gb, pauses = true)))
        check("a pausing limit's 100% is the pause", UsageEvent.changes(warn.copy(limits = pausing.limits), pausing).isEmpty(), true)
        val paused = pausing.copy(paused = mapOf("tv" to PauseInfo("daily", "2026-11-30")))
        check("paused at the limit", UsageEvent.changes(pausing, paused).map { it.text }, listOf("was paused at its daily limit"))
        val nextDay = paused.copy(day = "2026-12-01", paused = emptyMap(), usage = emptyMap())
        check("back the next day", UsageEvent.changes(paused, nextDay).map { it.text + "/" + it.detail }, listOf("has internet again/a new day started"))
        check("a new limit", UsageEvent.changes(UsageState(day = "2026-11-30"), a).map { it.text }, listOf("got a usage limit"))
        check("and what it says", UsageEvent.changes(UsageState(day = "2026-11-30"), a)[0].detail, "1 GB a day, alerts only")
        usageWarnAt = 0
        check("no warning level, no warning", UsageEvent.changes(a, warn).isEmpty(), true)
        check("the limit's words", UsageLimit(gb, 20 * gb, true).summary, "1 GB a day and 20 GB a month, pauses at 100%")
        check("the tightest of two", UsageLimit(gb, 20 * gb).tightest(DeviceUsage(todayDown = gb / 2, monthDown = gb))?.text, "50% of 1 GB a day")
    }

    @Test fun sizes() {
        check("1.5 GB", LimitSize.bytes("1.5", LimitSize.Unit.GB), 1_610_612_736L); check("a comma", LimitSize.bytes("0,5", LimitSize.Unit.GB), 536_870_912L)
        for (bad in listOf("", "0", "-1", "x", "9999999999", "1e30", "nan", "inf", "0.0000000001")) {
            check("not a size: $bad", LimitSize.bytes(bad, LimitSize.Unit.GB) == null, true)
        }
        for ((b, t, un) in listOf(Triple(1_610_612_736L, "1.5", LimitSize.Unit.GB), Triple(107_374_182_400L, "100", LimitSize.Unit.GB),
                                   Triple(524_288_000L, "500", LimitSize.Unit.MB), Triple(1_127_428_915L, "1.05", LimitSize.Unit.GB))) {
            check("split $b", LimitSize.split(b).first, t); check("unit $b", LimitSize.split(b).second, un)
        }
        check("LimitSize trims whitespace", LimitSize.bytes(" 20 ", LimitSize.Unit.GB), 20 * 1_073_741_824L)
        check("a letter after the number isn't a number", LimitSize.bytes("1.5f", LimitSize.Unit.GB), null)
    }

    @Test fun rules() {
        val t = "USAGEAT\t1764500000\t2026-11-30\nUSAGE\ta\t1\t2\t3\t4\nUSAGE\tb\t10\t20\t30\t40\nPERSON\ta\tAnna B.\nPERSON\tb\tAnna B.\nPLIMIT\tAnna B.\t100\t0\tpause\nPEXPIRY\tAnna B.\t2026-12-02\nEXPIRY\ta\t2026-12-31\nLABEL\ta\t客厅\nCAP\ta\t20000\t0\nHOURS\ta\t1-5 07:00-22:00;6 22:00-02:00\nPAUSED\tb\tdaily\t2026-11-30\tAnna B.\nPAUSED\ta\thours\t2026-11-30\n"
        val u = UsageState.parse(t)!!
        check("people", u.people.map { "${it.name}: ${it.devices.joinToString(" ")}" }, listOf("Anna B.: a b"))
        check("their data together", u.usageOfPerson("Anna B."), DeviceUsage(11, 22, 33, 44))
        check("the earlier last day counts", u.expiryNote("a")!!.soon, true)
        check("a device without its own", u.expiryNote("b") != null, true)
        check("label", listOf(u.title("a"), u.title("b")), listOf("客厅", "b"))
        check("cap", u.caps["a"], SpeedCap(20000, 0))
        check("paused with the person", u.paused["b"]?.person, "Anna B.")
        check("outside its hours", u.paused["a"]?.person == null && u.paused["a"]?.reason == "hours", true)
        check("an old pause line", UsageState.parse("USAGEAT\t1\t2026-11-30\nPAUSED\tx\tmanual\t2026-11-30")!!.paused["x"], PauseInfo("manual", "2026-11-30"))
        check("hours round trip", u.hours["a"]?.spec, "1-5 07:00-22:00;6 22:00-02:00")
        for (bad in listOf("", "8 07:00-22:00", "5-1 07:00-22:00", "1 7:00-22:00", "1 07:60-22:00", "1 24:00-24:00", "1 07:00-24:01", "1 07:00-22:00;",
                           "1 07:00-22:00;".repeat(7) + "1 07:00-22:00")) {
            check("not hours: ${bad.take(16)}", InternetHours.fromSpec(bad) == null, true)
        }
        check("until midnight", InternetHours.fromSpec("1-7 00:00-24:00")?.spec, "1-7 00:00-24:00")
        check("hours in words", InternetHours.fromSpec("1-5 07:00-22:00;6 08:00-23:30")?.summary, "Mon–Fri 07:00–22:00, Sat 08:00–23:30")
        check("every day", InternetHours.fromSpec("1-7 07:00-22:00")?.summary, "Every day 07:00–22:00")
        check("speeds", listOf("", "20", "0,5", "abc", "0.01", "20000").map { SpeedCap.argument(it) }, listOf("0", "20", "0.5", null, null, null))
        check("ten stays ten", SpeedCap.argument("10"), "10")
        check("speeds in words", listOf(SpeedCap(20000, 5000).summary, SpeedCap(1500, 0).summary, SpeedCap().summary), listOf("20 Mbit/s down, 5 Mbit/s up", "1.5 Mbit/s down", ""))
        check("texts", listOf("  Anna ", "-x", "@x", "none", "", "a\tb", "x".repeat(41)).map { ServerText.clean(it) }, listOf("Anna", null, null, null, null, null, null))
        check("a name of 40 characters", ServerText.clean("x".repeat(40)) != null, true)
        check("Chinese names are one character each", ServerText.clean("客".repeat(40)) != null, true)
    }

    @Test fun places() {
        val t = "USAGEAT\t1\t2026-11-30\nPERSON\ta\tAnn\nPLACES\ta\t2\tpause\nPLACES\tb\t20\talert\nPPLACES\tAnn\t3\talert\nINUSE\ta\t3\t81.2.69.0,2001:db8:1::\nINUSE\tc\t1\t81.2.69.0\nPAUSED\ta\tplaces\t2026-11-30\nPAUSED\tb\tplaces\t2026-11-30\tAnn\n"
        val u = UsageState.parse(t)!!
        check("the limits", listOf(u.places["a"], u.places["b"], u.personPlaces["Ann"]), listOf(PlacesLimit(2, true), PlacesLimit(20), PlacesLimit(3)))
        check("in use", u.inUse, mapOf("a" to InUse(3, listOf("81.2.69.0", "2001:db8:1::"))))
        check("in words", listOf(u.places["a"]!!.summary, u.personPlaces["Ann"]!!.summary, u.inUse["a"]!!.label), listOf("At most 2, pauses", "At most 3, tells you", "In use from 3 places"))
        check("the pause", listOf(u.paused["a"]!!.label, u.paused["b"]!!.label), listOf("Paused: in use from too many places. Back by itself later.", "Paused with Ann's devices: too many in use at once. Turn the VPN off on one."))
        val p = SnapshotParser()
        p.feed("SNAPSHOT\t1")
        for (line in t.split("\n").filter { it.isNotEmpty() }) p.feed(line)
        check("in the live stream", p.feed("END")?.usage?.inUse?.get("a")?.count, 3)
        val before = UsageState(day = "2026-11-30")
        val after = before.copy(paused = mapOf("a" to PauseInfo("places", "2026-11-30")))
        check("paused, then back", listOf(UsageEvent.changes(before, after).map { it.text }, UsageEvent.changes(after, before).map { it.text + "/" + it.detail }),
            listOf(listOf("was paused: in use from too many places"), listOf("has internet again/")))
        val together = before.copy(paused = mapOf("a" to PauseInfo("places", "2026-11-30", "Ann")))
        check("paused with a person's devices", UsageEvent.changes(before, together).map { it.text + "/" + it.detail }, listOf("was paused with Ann's devices: too many in use at once/back by itself later"))
        val r = ConnectionReport.parse("REPORT\t1000\t900\t100\t990\nDEV\tphone\tgood\t0\t0\t0\t0\t0\t1\t0\nISSUE\tphone\twarn\tplaces\t3\nISSUE\tphone\tinfo\tpaused\tplaces\nISSUE\tphone\tinfo\tpaused\tdevices\nEND\n")!!
        check("the report", r.devices.first().issues.map { it.text }, listOf("In use from up to 3 places at once.", "It was paused for being in use from too many places.", "It was paused with the other devices of its person: too many were in use at once."))
        check("its advice", r.devices.first().issues.first().advice, "If you didn't share it, replace its keys. Otherwise give each device its own profile.")
        val demo = UsageState.parse(DemoData.usage("Tokyo").joinToString("\n"))!!
        check("the demo", listOf(demo.inUse["pixel-8"]?.count, demo.places["pixel-8"]?.max, demo.personPlaces["Alex"]?.max), listOf(3, 3, 2))
    }

    @Test fun people() {
        // limitAttention counts personLimits and ignores hours
        val ua = UsageState(day = "2026-11-30", person = mapOf("d1" to "Pat"), usage = mapOf("d1" to DeviceUsage(90, 0, 90, 0)),
            personLimits = mapOf("Pat" to UsageLimit(100, 0, false)), paused = mapOf("d2" to PauseInfo("hours", "2026-11-30")))
        val attn = ua.limitAttention(0.8)
        check("limitAttention counts personLimits and ignores hours", listOf(attn.first, attn.second), listOf(0, 1))

        // limits worth a look
        var l = UsageState(
            limits = mapOf("near" to UsageLimit(100, 0, true), "far" to UsageLimit(100), "stopped" to UsageLimit(100, 0, true)),
            usage = mapOf("near" to DeviceUsage(todayDown = 90), "far" to DeviceUsage(todayDown = 10), "stopped" to DeviceUsage(todayDown = 100)),
            paused = mapOf("stopped" to PauseInfo("daily", "2026-12-01"), "night" to PauseInfo("hours", "2026-12-01")))
        val at = l.limitAttention(0.8)
        check("paused is counted, but not the hours", at.first, 1)
        check("near a limit, but not one that's paused", at.second, 1)
        check("no warning level", l.limitAttention(null).second, 0)
        check("a warning at 100%", l.limitAttention(1.0).second, 0)
        check("a warning at 5%", l.limitAttention(0.05).second, 2)
        check("nothing known", UsageState().limitAttention(0.8).first, 0)
        l = l.copy(personLimits = mapOf("Anna" to UsageLimit(monthly = 100, pauses = false)), person = mapOf("a" to "Anna"),
            usage = l.usage + ("a" to DeviceUsage(monthDown = 95)))
        check("a person near a limit counts too", l.limitAttention(0.8).second, 2)
        l = l.copy(personLimits = mapOf("Anna" to UsageLimit(monthly = 100, pauses = true)),
            paused = l.paused + ("a" to PauseInfo("monthly", "2026-12-01", "Anna")))
        check("a person who is paused counts once", listOf(l.limitAttention(0.8).second, l.limitAttention(0.8).first), listOf(1, 2))
    }

    @Test fun uncounted() {
        val un = UsageState.parse("USAGEAT\t1\t2026-11-30\nUNCOUNTED\treality\nUNCOUNTED\thysteria2\n")!!
        check("what isn't counted is named", un.uncountedNote, "Data on Reality isn't counted here. Data on Hysteria2 is counted when counting is switched on.")
        check("and what is when counting is on", UsageState.parse("USAGEAT\t1\t2026-11-30\nUNCOUNTED\ttuic\nUNCOUNTED\tshadowsocks\n")!!.uncountedNote,
            "Data on TUIC v5 and Shadowsocks 2022 is counted when counting is switched on.")
        check("nothing to name", UsageState.parse("USAGEAT\t1\t2026-11-30\n")!!.uncountedNote == null, true)

        // Uncounted traffic estimation (ignores ~5-8% VPN overhead, surfaces >10% excess & one-way server traffic)
        val gb = 1_073_741_824L
        check("uncountedBytes ignores 6% VPN encapsulation overhead", UsageState.uncountedBytes((10.6 * gb).toLong(), (10.6 * gb).toLong(), 10 * gb), 0L)
        check("uncountedBytes detects uncounted Reality/add-on traffic", UsageState.uncountedBytes(16 * gb, 16 * gb, 10 * gb), 6 * gb)
        check("uncountedBytes detects one-way server updates", UsageState.uncountedBytes(2 * gb, 50_000_000, 0), 2 * gb)

        // UsageState.totalUsage and personRows rollup (including unassigned bucket)
        val us = UsageState(
            usage = mapOf("tv" to DeviceUsage(100, 50, 1000, 200), "phone" to DeviceUsage(40, 10, 300, 100), "guest" to DeviceUsage(20, 5, 500, 50)),
            person = mapOf("tv" to "Alex", "phone" to "Alex"))
        check("UsageState.totalUsage sums devices", listOf(us.totalUsage.today, us.totalUsage.month), listOf(225L, 2150L))
        check("UsageState.personRows groups person + unassigned",
            us.personRows(true).map { "${it.name ?: "other"}:${it.deviceCount}:${it.usage.month}" }, listOf("Alex:2:1600", "other:1:550"))
    }

    @Test fun trafficDays() = inZones {
        val start = DayTraffic("2026-03-08", 1, 2).date.atZone(java.time.ZoneId.systemDefault())
        check("a day starts at midnight", listOf(start.hour, start.minute, start.dayOfMonth), listOf(0, 0, 8))
        check("a bad day is now", Math.abs(DayTraffic("x", 1, 2).date.secondsSince(Instant.now())) < 60, true)
        check("a day's hours", HourTraffic(7, 1, 2).label, "07:00")
        check("a day's total", DayTraffic("2026-12-06", 1000, 500).total, 1500L)
    }

    @Test fun lastDay() = inZones {
        val noon = ServerDay.date("2026-11-30")!!
        check("today only", GuestPass.lastDay(0, noon), "2026-11-30")
        check("a week", GuestPass.lastDay(7, noon), "2026-12-07")
        check("never before today", GuestPass.lastDay(-3, noon), "2026-11-30")
        check("the first free guest name", GuestPass.nextName(listOf("Guest-1", "guest-2", "tv")), "guest-3")
        val combined = GuestPass.combineLinks(listOf(
            "Tokyo" to listOf("vless://u@1.2.3.4:443#phone-reality"),
            "USA" to listOf("hysteria2://p@5.6.7.8:8444#phone-hy2", "vless://u@1.2.3.4:443#Tokyo%20%C2%B7%20phone-reality")))
        check("GuestPass.combineLinks prefixes server and dedupes", combined.size, 2)
        check("GuestPass.combineLinks tags Tokyo and USA", listOf(combined[0].contains("Tokyo"), combined[1].contains("USA")), listOf(true, true))
        check("and the tag is encoded", combined[0], "vless://u@1.2.3.4:443#Tokyo%20%C2%B7%20phone-reality")
    }

    @Test fun inTheDefaultZone() {
        TimeZone.setDefault(TimeZone.getTimeZone("Asia/Shanghai"))
        check("the day in this zone", ServerDay.string(Instant.parse("2026-11-30T17:00:00Z")), "2026-12-01")
        TimeZone.setDefault(TimeZone.getTimeZone("America/Santiago"))
        check("and in another", ServerDay.string(Instant.parse("2026-11-30T17:00:00Z")), "2026-11-30")
    }

    @Test fun words() {
        check("a pause by hours", PauseInfo("hours", "2026-12-01").label, "Outside its internet hours")
        check("a person's pause", PauseInfo("daily", "2026-12-01", "Anna").label, "Paused: Anna's daily limit is reached. Back at midnight.")
        check("a number in a sentence", tr("%lld times", 4), "4 times")
    }
}
