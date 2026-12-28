package local.vpnsync.model

import java.time.Instant
import java.time.LocalDate
import java.time.temporal.ChronoUnit
import java.util.Locale
import java.util.UUID
import local.vpnsync.tr

// Data usage, limits, last days and pauses as each server reports them (vpn-usage: USAGEAT / USAGE /
// LIMIT / EXPIRY / PAUSED / PLACES / PPLACES / INUSE lines), and the limit events that follow from two reports.

data class DeviceUsage(
    val todayDown: Long = 0, val todayUp: Long = 0, val monthDown: Long = 0, val monthUp: Long = 0,
) {
    val today: Long get() = todayDown + todayUp
    val month: Long get() = monthDown + monthUp
    operator fun plus(o: DeviceUsage) = DeviceUsage(todayDown + o.todayDown, todayUp + o.todayUp, monthDown + o.monthDown, monthUp + o.monthUp)
}

/** The limit closest to being reached: how much of it is used, and "86% of 1.5 GB a day". */
data class Tightest(val fraction: Double, val text: String)

data class UsageLimit(
    val daily: Long = 0, val monthly: Long = 0,
    val pauses: Boolean = false,            // false: alert only
) {
    /** "1.5 GB a day and 20 GB a month, pauses at 100%" */
    val summary: String get() {
        val tail = if (pauses) tr("pauses at 100%") else tr("alerts only")
        if (daily > 0 && monthly > 0) return tr("%@ a day and %@ a month, %@", formatBytes(daily), formatBytes(monthly), tail)
        if (daily > 0) return tr("%@ a day, %@", formatBytes(daily), tail)
        if (monthly > 0) return tr("%@ a month, %@", formatBytes(monthly), tail)
        return tail
    }

    /** The limit closest to being reached: fraction used and "86% of 1.5 GB a day". */
    fun tightest(u: DeviceUsage): Tightest? {
        var best: Tightest? = null
        if (daily > 0) {
            val f = u.today.toDouble() / daily.toDouble()
            best = Tightest(f, tr("%lld%% of %@ a day", (minOf(f, 9.99) * 100).toInt(), formatBytes(daily)))
        }
        if (monthly > 0) {
            val f = u.month.toDouble() / monthly.toDouble()
            if (best == null || f > best.fraction) best = Tightest(f, tr("%lld%% of %@ a month", (minOf(f, 9.99) * 100).toInt(), formatBytes(monthly)))
        }
        return best
    }
}

data class PauseInfo(
    val reason: String,            // manual, daily, monthly, expired, places, hours, overage
    val since: String,             // yyyy-mm-dd
    val person: String? = null,    // the pause is the person's, not only this device's
) {
    val label: String get() {
        val p = person
        if (p != null) {
            return when (reason) {
                "daily" -> tr("Paused: %@'s daily limit is reached. Back at midnight.", p)
                "monthly" -> tr("Paused: %@'s monthly limit is reached. Back on the 1st.", p)
                "expired" -> tr("Expired with %@'s last day. Change it to bring it back.", p)
                "overage" -> tr("Paused: the server is near its monthly data allowance. Back when the next month starts.")
                "places" -> tr("Paused with %@'s devices: too many in use at once. Turn the VPN off on one.", p)
                else -> tr("Paused with %@'s devices", p)
            }
        }
        return when (reason) {
            "hours" -> tr("Outside its internet hours")
            "places" -> tr("Paused: in use from too many places. Back by itself later.")
            "daily" -> tr("Paused: daily limit reached. Back at midnight.")
            "monthly" -> tr("Paused: monthly limit reached. Back on the 1st.")
            "expired" -> tr("Expired. Change its last day to bring it back.")
            "overage" -> tr("Paused: the server is near its monthly data allowance. Back when the next month starts.")
            else -> tr("Paused by you")
        }
    }
}

/** A calendar day as the server writes it (yyyy-mm-dd), whatever the calendar set on this device. */
object ServerDay {
    private fun localDate(d: Instant): LocalDate = d.local().toLocalDate()

    /** Noon, so the day stays the day across clock changes; null when it isn't one. */
    fun date(s: String): Instant? {
        val p = s.split("-").filter { it.isNotEmpty() }.mapNotNull { it.toIntOrNull() }
        if (p.size != 3 || s.length != 10) return null
        val day = try { LocalDate.of(p[0], p[1], p[2]) } catch (e: Exception) { return null }
        return day.atTime(12, 0).atZone(zone()).toInstant()
    }
    fun string(d: Instant): String {
        val c = localDate(d)
        return "%04d-%02d-%02d".format(Locale.ROOT, c.year, c.monthValue, c.dayOfMonth)
    }
    fun days(from: String, to: String): Int? {
        val x = date(from) ?: return null
        val y = date(to) ?: return null
        return ChronoUnit.DAYS.between(localDate(x), localDate(y)).toInt()
    }
    /** "31 Dec 2026" */
    fun label(s: String): String = date(s)?.let { abbreviatedDate(it) } ?: s
}

/** A usage limit's size as typed: "1.5" and GB. */
object LimitSize {
    enum class Unit(val raw: String) { MB("MB"), GB("GB") }

    /** null when it isn't a usable number (or is under a byte, or too large to mean anything). */
    fun bytes(text: String, unit: Unit): Long? {
        val clean = text.trimSpaces().replace(",", ".")
        val d = swiftDouble(clean) ?: return null
        if (!(d > 0 && d < 1_000_000)) return null
        val b = (d * (if (unit == Unit.GB) 1_073_741_824 else 1_048_576)).toLong()
        return if (b >= 1) b else null
    }
    fun split(b: Long): Pair<String, Unit> {
        val gb = b.toDouble() / 1_073_741_824
        return if (gb >= 1) Pair(trim(gb), Unit.GB) else Pair(trim(b.toDouble() / 1_048_576), Unit.MB)
    }
    private fun trim(d: Double): String =
        if (d == Math.rint(d)) d.toLong().toString() else cFormat(d, 2).replace(Regex("""\.?0+$"""), "")
}

/** Something that happened to a device's limit or pause, for the Activity list. */
data class UsageEvent(
    val time: Instant,
    val device: String,
    val kind: Kind,
    val text: String,              // "used 80% of its daily limit"
    val detail: String,            // "1.2 GB of 1.5 GB today"
) {
    enum class Kind { nearing, reached, paused, resumed, limitSet, limitRemoved }
    val id: String = UUID.randomUUID().toString()

    private class Crossing(val daily: Boolean, val cap: Long, val was: Long, val now: Long, val same: Boolean)

    companion object {
        /**
         * What changed between two reports from the same server. The first report after launch
         * has nothing to compare with, so it adds no events.
         */
        fun changes(old: UsageState, new: UsageState): List<UsageEvent> {
            val out = mutableListOf<UsageEvent>()
            fun add(n: String, k: Kind, text: String, detail: String = "") {
                out.add(UsageEvent(new.time, n, k, text, detail))
            }
            val sameDay = old.day == new.day
            val sameMonth = old.day.take(7) == new.day.take(7)
            val names = (old.limits.keys + new.limits.keys + old.paused.keys + new.paused.keys + old.expiry.keys + new.expiry.keys)
                .toSet().sortedWith(standardOrder)
            for (n in names) {
                val ol = old.limits[n]
                val nl = new.limits[n]
                val op = old.paused[n]
                val np = new.paused[n]
                val ou = old.usage[n] ?: DeviceUsage()
                val nu = new.usage[n] ?: DeviceUsage()
                if (ol != nl) {
                    if (nl != null) add(n, Kind.limitSet, if (ol == null) tr("got a usage limit") else tr("has a new usage limit"), nl.summary)
                    else add(n, Kind.limitRemoved, tr("has no usage limit now"))
                } else if (nl != null) {
                    // crossings of an unchanged limit; a pausing limit's 100% shows as the pause below
                    for (c in listOf(Crossing(true, nl.daily, ou.today, nu.today, sameDay),
                                     Crossing(false, nl.monthly, ou.month, nu.month, sameMonth))) {
                        if (c.cap <= 0) continue
                        val isDaily = c.daily
                        val a = if (c.same) c.was.toDouble() / c.cap.toDouble() else 0.0
                        val b = c.now.toDouble() / c.cap.toDouble()
                        val detail = if (isDaily) tr("%@ of %@ today", formatBytes(c.now), formatBytes(c.cap))
                                     else tr("%@ of %@ this month", formatBytes(c.now), formatBytes(c.cap))
                        val tailPause = if (nl.pauses) tr(", pauses at 100%") else ""
                        val w = usageWarnFraction
                        if (a < 1 && b >= 1) {
                            if (!nl.pauses) add(n, Kind.reached, if (isDaily) tr("reached its daily limit") else tr("reached its monthly limit"), detail + tr(", alerts only"))
                        } else if (w != null && a < w && b >= w) {
                            add(n, Kind.nearing, if (isDaily) tr("used %lld%% of its daily limit", (b * 100).toInt()) else tr("used %lld%% of its monthly limit", (b * 100).toInt()), detail + tailPause)
                        }
                    }
                }
                if (old.expiry[n] != new.expiry[n]) {
                    val d = new.expiry[n]
                    if (d != null) add(n, Kind.limitSet, tr("has internet until %@", ServerDay.label(d)))
                    else add(n, Kind.limitRemoved, tr("has no last day now"))
                }
                if (np != null && np.reason == "expired" && op?.reason != "expired") {
                    val last = np.person?.let { new.personExpiry[it] } ?: new.expiry[n]
                    add(n, Kind.paused, tr("expired and was paused"), last?.let { tr("its last day was %@", ServerDay.label(it)) } ?: "")
                } else if (op?.reason == "expired" && np == null) {
                    add(n, Kind.resumed, tr("has internet again"), tr("its last day was changed"))
                } else if (op == null && np != null) {
                    val pu = np.person?.let { new.usageOfPerson(it) } ?: nu
                    when (np.reason) {
                        "hours" -> add(n, Kind.paused, tr("is outside its internet hours"), "")
                        "daily" -> add(n, Kind.paused, tr("was paused at its daily limit"),
                            tr("%@ today, back at midnight", formatBytes(pu.today)))
                        "monthly" -> add(n, Kind.paused, tr("was paused at its monthly limit"),
                            tr("%@ this month, back on the 1st", formatBytes(pu.month)))
                        "places" -> add(n, Kind.paused, np.person?.let { tr("was paused with %@'s devices: too many in use at once", it) } ?: tr("was paused: in use from too many places"),
                            tr("back by itself later"))
                        "overage" -> add(n, Kind.paused, tr("was paused near the server's data allowance"),
                            tr("back when the next month starts"))
                        else -> add(n, Kind.paused, tr("was paused by you"), tr("stays connected, no internet"))
                    }
                } else if (op != null && np == null) {
                    val lifted = (op.reason == "daily" && !sameDay) || ((op.reason == "monthly" || op.reason == "overage") && !sameMonth) || op.reason == "hours" || op.reason == "places"
                    val resumedDetail: String
                    if (op.reason == "hours") resumedDetail = tr("its internet hours began")
                    else if (op.reason == "places") resumedDetail = ""
                    else if (lifted) resumedDetail = if (op.reason == "daily") tr("a new day started") else tr("a new month started")
                    else if (op.reason == "manual" || op.reason == "overage") resumedDetail = ""
                    else resumedDetail = if (op.reason == "daily") tr("won't be paused again today") else tr("won't be paused again this month")
                    add(n, Kind.resumed, if (lifted) tr("has internet again") else tr("was resumed"), resumedDetail)
                }
            }
            return out
        }
    }
}

/** Everyone with a device, with their devices. */
data class PersonDevices(val name: String, val devices: List<String>)

/** One complete report from a server. */
data class UsageState(
    var time: Instant = Instant.now(),
    var day: String = "",                  // the server's "today", in this Mac's time zone once a limit was set
    var usage: Map<String, DeviceUsage> = emptyMap(),
    var limits: Map<String, UsageLimit> = emptyMap(),
    var paused: Map<String, PauseInfo> = emptyMap(),
    var expiry: Map<String, String> = emptyMap(),   // the last day a device has internet, yyyy-mm-dd
    var person: Map<String, String> = emptyMap(),           // device -> who uses it
    var personLimits: Map<String, UsageLimit> = emptyMap(),
    var personExpiry: Map<String, String> = emptyMap(),
    var labels: Map<String, String> = emptyMap(),           // device -> the name shown for it
    var caps: Map<String, SpeedCap> = emptyMap(),
    var hours: Map<String, InternetHours> = emptyMap(),
    var places: Map<String, PlacesLimit> = emptyMap(),
    var personPlaces: Map<String, PlacesLimit> = emptyMap(),
    var inUse: Map<String, InUse> = emptyMap(),             // only devices in use from two places or more
    /** VPNs on this server whose data isn't in any of these numbers (reality, or an add-on). */
    var uncounted: List<String> = emptyList(),
    /** Today's hourly VPN traffic buckets (0...23), from HOUR lines in vpn-usage. */
    var hourly: Map<Int, HourTraffic> = emptyMap(),
) {
    /** All 24 hours (0...23), filling zeroes where no traffic was recorded. */
    val hourlySeries: List<HourTraffic> get() = (0 until 24).map { h -> hourly[h] ?: HourTraffic(h, 0, 0) }

    /** "Data on Reality isn't counted here. Data on Hysteria2 is counted when counting is switched on."; null when all is. */
    val uncountedNote: String? get() {
        val later = uncounted.filter { it in countable }
        val never = uncounted.filter { it !in countable }
        fun list(ids: List<String>) = joinNames(ids.map { portLabel(it) })
        val notes = (if (never.isEmpty()) emptyList() else listOf(tr("Data on %@ isn't counted here.", list(never)))) +
            (if (later.isEmpty()) emptyList() else listOf(tr("Data on %@ is counted when counting is switched on.", list(later))))
        if (notes.isEmpty()) return null
        return if (notes.size == 2) sentences(notes[0], notes[1]) else notes[0]
    }

    /** Paused devices (not counting internet hours, which are scheduled) and devices or people at or past `warn`. */
    fun limitAttention(warn: Double?): Pair<Int, Int> {
        val p = paused.values.count { it.reason != "hours" }
        if (warn == null) return Pair(p, 0)
        var n = 0
        for ((name, lim) in limits) if (paused[name] == null) {
            val t = lim.tightest(usage[name] ?: DeviceUsage())
            if (t != null && t.fraction >= warn) n += 1
        }
        for ((who, lim) in personLimits) if (!lim.pauses || !paused.values.any { it.person == who }) {
            val t = lim.tightest(usageOfPerson(who))
            if (t != null && t.fraction >= warn) n += 1
        }
        return Pair(p, n)
    }

    /** What to call a device: its label, else its name. */
    fun title(device: String): String = labels[device] ?: device
    /** Everyone with a device here, with their devices. */
    val people: List<PersonDevices> get() =
        person.keys.groupBy { person[it] ?: "" }
            .map { (name, devices) -> PersonDevices(name, devices.sortedWith(standardOrder)) }
            .sortedWith { a, b -> localizedStandardCompare(a.name, b.name) }
    /** A person's data: that of their devices together. */
    fun usageOfPerson(p: String): DeviceUsage =
        person.filter { it.value == p }.keys.fold(DeviceUsage()) { sum, d -> sum + (usage[d] ?: DeviceUsage()) }

    /** Total counted VPN usage across every device. */
    val totalUsage: DeviceUsage get() = usage.values.fold(DeviceUsage()) { sum, u -> sum + u }

    /** Usage rolled up by person, plus an unassigned bucket (person == null) when any ungrouped device has usage. */
    data class PersonUsageRow(
        val name: String?,          // null = unassigned devices
        val deviceCount: Int,
        val usage: DeviceUsage,
        val limit: UsageLimit?,
        val paused: Boolean,
    ) {
        val id: String get() = name ?: "\u0000unassigned"
    }

    fun personRows(byMonth: Boolean): List<PersonUsageRow> {
        val rows = mutableListOf<PersonUsageRow>()
        for (p in people) {
            val u = usageOfPerson(p.name)
            val lim = personLimits[p.name]
            val isPaused = p.devices.any { paused[it] != null }
            val amount = if (byMonth) u.month else u.today
            if (amount > 0 || lim != null || isPaused) {
                rows.add(PersonUsageRow(p.name, p.devices.size, u, lim, isPaused))
            }
        }
        val assigned = person.keys
        val unassignedNames = (usage.keys + limits.keys + paused.keys) - assigned
        val unassignedUsage = unassignedNames.fold(DeviceUsage()) { sum, d -> sum + (usage[d] ?: DeviceUsage()) }
        val unassignedAmount = if (byMonth) unassignedUsage.month else unassignedUsage.today
        if (unassignedAmount > 0) {
            val count = unassignedNames.count { (if (byMonth) (usage[it]?.month ?: 0) else (usage[it]?.today ?: 0)) > 0 }
            rows.add(PersonUsageRow(null, count, unassignedUsage, null, false))
        }
        return rows.sortedWith { a, b ->
            if (a.paused != b.paused) return@sortedWith if (a.paused) -1 else 1
            val av = if (byMonth) a.usage.month else a.usage.today
            val bv = if (byMonth) b.usage.month else b.usage.today
            if (av != bv) return@sortedWith if (av > bv) -1 else 1
            val x = a.name
            val y = b.name
            when {
                x != null && y != null -> localizedStandardCompare(x, y)
                x != null -> -1
                y != null -> 1
                else -> 0
            }
        }
    }

    /** "until 31 Dec 2026" for a person's last day. */
    fun expiryNoteOfPerson(p: String): ExpiryNote? = personExpiry[p]?.let { dayNote(it) }

    /** "until 31 Dec 2026", "last day today", "expired"; null when it has no last day. Soon: 3 days or fewer. */
    fun expiryNote(name: String): ExpiryNote? {
        // its own last day or its person's, whichever comes first
        return listOfNotNull(expiry[name], person[name]?.let { personExpiry[it] }).minOrNull()?.let { dayNote(it) }
    }
    private fun dayNote(last: String): ExpiryNote? {
        val left = ServerDay.days(day, last) ?: return null
        if (left < 0) return ExpiryNote(tr("expired after %@", ServerDay.label(last)), true)
        if (left == 0) return ExpiryNote(tr("last day today"), true)
        return ExpiryNote(tr("until %@", ServerDay.label(last)), left <= 3)
    }

    /** Feeds one report line; returns false for lines that aren't part of a report. */
    fun apply(f: List<String>): Boolean {
        fun n(i: Int): Long = f.getOrNull(i)?.toLongOrNull() ?: 0
        val key = f.firstOrNull() ?: ""
        when {
            key == "USAGEAT" -> {
                if (n(1) > 0) time = instantOf(n(1)); day = f.getOrNull(2) ?: ""
            }
            key == "USAGE" && f.size >= 6 -> usage = usage + (f[1] to DeviceUsage(n(2), n(3), n(4), n(5)))
            key == "LIMIT" && f.size >= 5 -> limits = limits + (f[1] to UsageLimit(n(2), n(3), f[4] == "pause"))
            key == "PAUSED" && f.size >= 4 ->
                paused = paused + (f[1] to PauseInfo(f[2], f[3], f.getOrNull(4)?.let { if (it.isEmpty()) null else it }))
            key == "EXPIRY" && f.size >= 3 -> expiry = expiry + (f[1] to f[2])
            key == "PERSON" && f.size >= 3 -> person = person + (f[1] to f[2])
            key == "PLIMIT" && f.size >= 5 -> personLimits = personLimits + (f[1] to UsageLimit(n(2), n(3), f[4] == "pause"))
            key == "PEXPIRY" && f.size >= 3 -> personExpiry = personExpiry + (f[1] to f[2])
            key == "LABEL" && f.size >= 3 -> labels = labels + (f[1] to f[2])
            key == "CAP" && f.size >= 4 -> caps = caps + (f[1] to SpeedCap(n(2).toInt(), n(3).toInt()))
            key == "HOURS" && f.size >= 3 -> InternetHours.fromSpec(f[2])?.let { hours = hours + (f[1] to it) }
            key == "PLACES" && f.size >= 4 -> { if (n(2) > 0) places = places + (f[1] to PlacesLimit(n(2).toInt(), f[3] == "pause")) }
            key == "PPLACES" && f.size >= 4 -> { if (n(2) > 0) personPlaces = personPlaces + (f[1] to PlacesLimit(n(2).toInt(), f[3] == "pause")) }
            key == "INUSE" && f.size >= 4 -> { if (n(2) >= 2) inUse = inUse + (f[1] to InUse(n(2).toInt(), f[3].split(",").filter { it.isNotEmpty() })) }
            key == "UNCOUNTED" && f.size >= 2 -> uncounted = uncounted + f[1]
            key == "HOUR" && f.size >= 4 -> {
                val h = f[1].toIntOrNull()
                if (h != null && h in 0..23) hourly = hourly + (h to HourTraffic(h, n(2), n(3)))
            }
            else -> return false
        }
        return true
    }

    companion object {
        /** The sing-box add-ons: counted once counting is switched on for the server (vpn-addon count). */
        val countable: Set<String> = setOf("hysteria2", "shadowsocks", "tuic")

        /**
         * Estimates uncounted / non-VPN server traffic by comparing one-way NIC traffic (`max(rx, tx)`)
         * against counted VPN bytes. VPN encapsulation adds ~5-8% overhead, so only excess above 10%
         * (and at least 1 MB) is surfaced as uncounted traffic.
         */
        fun uncountedBytes(serverRx: Long, serverTx: Long, countedVPN: Long): Long {
            val oneWay = maxOf(serverRx, serverTx)
            if (oneWay <= countedVPN) return 0
            val excess = oneWay - countedVPN
            val threshold = maxOf(1_048_576L, oneWay / 10)
            return if (excess >= threshold) excess else 0
        }

        fun parse(text: String): UsageState? {
            val u = UsageState()
            var seen = false
            for (line in text.split("\n").filter { it.isNotEmpty() }) {
                val f = line.split("\t")
                if (f.firstOrNull() == "USAGEAT") seen = true
                if (seen) u.apply(f)
            }
            return if (seen) u else null
        }
    }
}

/** "until 31 Dec 2026", "last day today", "expired after …", and whether the day is near. */
data class ExpiryNote(val text: String, val soon: Boolean)

/** CSV / JSON exporter for traffic & usage reports (30-day daily traffic, hourly buckets, and per-device usage). */
object TrafficExport {
    private fun csvEscape(s: String): String {
        if (s.contains(",") || s.contains("\"") || s.contains("\n")) {
            return "\"" + s.replace("\"", "\"\"") + "\""
        }
        return s
    }

    fun csv(server: String, days: List<DayTraffic>, usage: UsageState?): String {
        val lines = mutableListOf("# VPN Sync Traffic Report — $server")
        if (usage != null && usage.usage.isNotEmpty()) {
            lines.add("")
            lines.add("# Device Usage (bytes)")
            lines.add("device,person,today_down,today_up,today_total,month_down,month_up,month_total")
            for ((name, du) in usage.usage.entries.sortedByDescending { it.value.month }) {
                val person = usage.person[name] ?: ""
                lines.add("${csvEscape(name)},${csvEscape(person)},${du.todayDown},${du.todayUp},${du.today},${du.monthDown},${du.monthUp},${du.month}")
            }
        }
        if (usage != null && usage.hourly.isNotEmpty()) {
            lines.add("")
            lines.add("# Hourly Traffic Today (bytes)")
            lines.add("hour,down,up,total")
            for (h in usage.hourlySeries) {
                lines.add("${h.label},${h.down},${h.up},${h.total}")
            }
        }
        if (days.isNotEmpty()) {
            lines.add("")
            lines.add("# Server Traffic Per Day (bytes)")
            lines.add("day,in_bytes,out_bytes,total_bytes")
            for (d in days.sortedBy { it.day }) {
                lines.add("${d.day},${d.rx},${d.tx},${d.total}")
            }
        }
        return lines.joinToString("\n") + "\n"
    }

    fun json(server: String, days: List<DayTraffic>, usage: UsageState?): String {
        val root = mutableMapOf<String, Any>("server" to server, "exported_at" to Instant.now().truncatedTo(ChronoUnit.SECONDS).toString())
        if (usage != null) {
            root["day"] = usage.day
            root["devices"] = usage.usage.entries.sortedByDescending { it.value.month }.map { (name, du) ->
                mapOf("name" to name, "person" to (usage.person[name] ?: ""), "today_down" to du.todayDown, "today_up" to du.todayUp,
                      "month_down" to du.monthDown, "month_up" to du.monthUp)
            }
            if (usage.hourly.isNotEmpty()) {
                root["hourly"] = usage.hourlySeries.map { mapOf("hour" to it.label, "down" to it.down, "up" to it.up, "total" to it.total) }
            }
        }
        root["daily"] = days.sortedBy { it.day }.map { mapOf("day" to it.day, "in" to it.rx, "out" to it.tx, "total" to it.total) }
        return prettyJson(root, "") + "\n"
    }

    /** JSON the way Foundation writes it with .prettyPrinted and .sortedKeys. */
    private fun prettyJson(v: Any, indent: String): String = when (v) {
        is Map<*, *> -> if (v.isEmpty()) "{\n\n$indent}" else {
            val inner = "$indent  "
            v.entries.sortedBy { it.key as String }.joinToString(",\n", "{\n", "\n$indent}") { (k, x) ->
                inner + jsonString(k as String) + " : " + prettyJson(x!!, inner)
            }
        }
        is List<*> -> if (v.isEmpty()) "[\n\n$indent]" else {
            val inner = "$indent  "
            v.joinToString(",\n", "[\n", "\n$indent]") { inner + prettyJson(it!!, inner) }
        }
        is String -> jsonString(v)
        else -> v.toString()
    }

    private fun jsonString(s: String): String {
        val b = StringBuilder("\"")
        for (c in s) when {
            c == '"' -> b.append("\\\"")
            c == '\\' -> b.append("\\\\")
            c == '/' -> b.append("\\/")
            c == '\n' -> b.append("\\n")
            c == '\r' -> b.append("\\r")
            c == '\t' -> b.append("\\t")
            c.code < 0x20 -> b.append("\\u%04X".format(c.code))
            else -> b.append(c)
        }
        return b.append('"').toString()
    }
}
