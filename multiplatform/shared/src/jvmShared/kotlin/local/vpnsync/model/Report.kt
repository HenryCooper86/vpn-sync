package local.vpnsync.model

import java.io.File
import java.time.Instant
import local.vpnsync.Strings
import local.vpnsync.probe.ProbeReport
import local.vpnsync.probe.ProbeResult
import local.vpnsync.tr

// The 24-hour connection report: what vpn-report found on the server (connections, drops and
// their reasons, faults), in words, plus what only this device can know: which VPN ports didn't
// answer from its own network, and which ports the Lightsail firewall closes.

enum class ReportVerdict {
    good, unstable, problem, paused, unused;

    val rawValue: String get() = name
    val label: String get() = when (this) {
        good -> tr("Good")
        unstable -> tr("Unstable")
        problem -> tr("Problem")
        paused -> tr("Paused")
        unused -> tr("Not connected")
    }
    /** Problems first, then what's unstable, then the rest. */
    val rank: Int get() = when (this) { problem -> 0; unstable -> 1; paused -> 2; good -> 3; unused -> 4 }
}

data class ReportSegment(
    val vpn: String,
    val start: Instant, val end: Instant,
    val reason: String,            // or "open": still connected
    val network: String?,          // 203.0.113.0: only the network is kept
    val count: Int = 1,            // a run of short connections (reason loop): how many
) {
    val id: String get() = "$vpn/${start.epochSecondsD}/${end.epochSecondsD}"
    val isOpen: Boolean get() = reason == "open"
    /** How it ended, or that it kept reconnecting. */
    val ending: String get() = if (count > 1) tr("kept reconnecting (%@)", reportTimes(count)) else reportReason(reason)
}

data class ReportIssue(
    val level: Level,
    val code: String,
    val values: List<String>,
) {
    enum class Level { bad, warn, info;
        companion object { fun fromRaw(s: String): Level? = entries.firstOrNull { it.name == s } }
    }
    val id: String get() = code + values.joinToString("/")
    private val n: Long get() = values.firstOrNull()?.toLongOrNull() ?: 0

    /** What happened, in a sentence. */
    val text: String get() = when (code) {
        "revoked" -> tr("Its OpenVPN certificate is revoked; it was refused %@.", reportTimes(n))
        "expired" -> tr("Its OpenVPN certificate has expired; it was refused %@.", reportTimes(n))
        "cert" -> tr("Its OpenVPN certificate was refused %@.", reportTimes(n))
        "shared" -> tr("The same profile may be in use on two devices: they replaced each other %lld times.", n)
        "places" -> tr("In use from up to %@ places at once.", values.firstOrNull() ?: "")
        "loop" -> {
            val d = shortTime(instantOf(swiftDouble(values.getOrNull(1) ?: "") ?: 0.0))
            tr("It was stuck reconnecting: %lld connections lasted under a minute, and it was back within a minute (last at %@).", n, d)
        }
        "interrupted" -> tr("The connection was interrupted %lld times and came back within 10 minutes.", n)
        "cuts" ->
            tr("On its newest network %@ connects and then goes silent (%@ of %@ times): it's probably blocked there.",
                portLabel(values.firstOrNull() ?: ""), values.getOrNull(2) ?: "?", values.getOrNull(3) ?: "?")
        "quiet" -> tr("WireGuard went quiet %lld times and came back within 10 minutes. A sleeping phone does this too.", n)
        "timeouts" -> tr("OpenVPN timed out %lld times: the device lost its network, or the connection was dropped on the way.", n)
        "resets" -> tr("OpenVPN's connection was reset %lld times, by the device or on the way.", n)
        "handshake" -> tr("%lld OpenVPN handshakes from this device or its network started but never finished: packets may be dropped on the way.", n)
        "server" -> tr("It was dropped %@ because its VPN or the server stopped.", reportTimes(n))
        "paused" ->
            when (values.firstOrNull() ?: "") {
                "daily" -> tr("It was paused at its daily limit.")
                "monthly" -> tr("It was paused at its monthly limit.")
                "expired" -> tr("It was paused after its last day.")
                "hours" -> tr("It was outside its internet hours.")
                "overage" -> tr("It was paused near the server's data allowance.")
                "places" -> tr("It was paused for being in use from too many places.")
                "devices" -> tr("It was paused with the other devices of its person: too many were in use at once.")
                else -> tr("It was paused by hand.")
            }
        "notrecording" ->
            if (n > 0) tr("The server hasn't recorded anything for %@.", reportSpan(n.toDouble()))
            else tr("The server hasn't recorded anything yet.")
        "since" -> {
            val d = abbreviatedDateTime(instantOf(n))
            tr("Recording began %@. Earlier than that, only OpenVPN is known, from its log.", d)
        }
        "svcdown" ->
            if (values.size > 1 && values[1] == "failed") tr("%@ has failed and isn't running.", portLabel(values[0]))
            else tr("%@ isn't running.", portLabel(values.firstOrNull() ?: ""))
        "svcfail" -> tr("%@ failed %@ and was started again.", portLabel(values.firstOrNull() ?: ""),
            reportTimes((if (values.size > 1) values[1] else "").toIntOrNull() ?: 0))
        "reboot" -> {
            val d = shortTime(instantOf(n))
            tr("The server restarted at %@, and nothing is known about the %@ before.", d,
                reportSpan(swiftDouble(if (values.size > 1) values[1] else "") ?: 0.0))
        }
        "oom" -> {
            val p = values.getOrNull(1)
            if (p != null && p.isNotEmpty()) tr("The server ran out of memory %@; %@ was stopped most.", reportTimes(n), p)
            else tr("The server ran out of memory %@.", reportTimes(n))
        }
        "ipchange" -> tr("The server's IP address changed.")
        "crl" -> tr("OpenVPN's revocation list has expired, so it refuses every device.")
        "strangers" -> tr("Failed OpenVPN attempts from addresses that never said who they were: %lld. Most are scans.", n)
        "fwclosed" -> {
            val port = if (values.size > 2) "${values[1].uppercase()} ${values[2]}" else ""
            tr("The cloud firewall closes %@ (%@).", portLabel(values.firstOrNull() ?: ""), port)
        }
        "moved" -> {
            val from = portLabel(values.getOrNull(0) ?: "")
            tr("It moved from %@ to %@ on %@: %@ may be blocked where it is now.", from, portLabel(values.getOrNull(1) ?: ""), ServerDay.label(values.getOrNull(2) ?: ""), from)
        }
        else -> code
    }

    /** What to do about it, when the evidence says. */
    val advice: String? get() = when {
        code == "revoked" || code == "expired" || code == "cert" -> tr("Remove the device and add it again for a new profile.")
        code == "shared" -> tr("Give each device its own profile.")
        code == "places" -> tr("If you didn't share it, replace its keys. Otherwise give each device its own profile.")
        code == "handshake" || code == "cuts" -> tr("Try another VPN on that network, or OpenVPN's second port.")
        code == "svcdown" || code == "svcfail" -> tr("Restart it from the services bar.")
        code == "crl" -> tr("Open Set Up… for the server, or renew the list on it.")
        code == "loop" ->
            if (((values.getOrNull(2) ?: "").toLongOrNull() ?: 0) > 0)
                tr("Another device from the same network range stayed connected, so the cause is probably on this one. Import its profile again, or try another VPN on it.")
            else tr("Try another VPN on it. If that one stays connected, import its OpenVPN profile again.")
        code == "oom" && values.getOrNull(1) == "fwupd" ->
            tr("fwupd updates hardware firmware, which a virtual server doesn't need. It can be turned off.")
        code == "oom" -> tr("Remove an add-on, or move to a plan with more memory.")
        code == "moved" -> tr("Nothing to do while it works. If other devices move off the same VPN, it's blocked on their networks: offer them another one.")
        code == "fwclosed" -> tr("Allow it in the server's cloud firewall.")
        code == "notrecording" -> tr("Open Set Up… for the server to update its tools.")
        else -> null
    }
}

/** Why a connection ended, and how many times. */
data class ReasonCount(val code: String, val count: Int)

data class DeviceReport(
    val name: String,
    val verdict: ReportVerdict,
    val online: Double,
    val connects: Int, val drops: Int, val interruptions: Int,
    val longestOffline: Double,
    val networks: Int,
    val isOnline: Boolean,
    val segments: List<ReportSegment> = emptyList(),
    val reasons: List<ReasonCount> = emptyList(),
    val issues: List<ReportIssue> = emptyList(),
) {
    val id: String get() = name
    /** The VPNs it used, in the order people know them. */
    val vpns: List<String> get() = listOf("openvpn", "wireguard", "reality", "amneziawg").filter { v -> segments.any { it.vpn == v } }
    val summary: String get() {
        if (segments.isEmpty()) return tr("Not connected in this time.")
        if (connects == 0 && drops == 0) return tr("Online %@, no drops.", reportSpan(online))
        return tr("Online %@, connected %@, dropped %@.", reportSpan(online), reportTimes(connects), reportTimes(drops))
    }
}

data class ServiceReport(
    val id: String,
    val restarts: Int, val failures: Int,
    val down: Double,
    val state: String,
)

data class ReportEvent(
    val time: Instant,
    val kind: String,              // reboot, ipchange, oom, gap, svc, pause, resume
    val subject: String,
    val detail: String,
) {
    val id: String get() = "${time.epochSecondsD}/$kind/$subject/$detail"
    val text: String get() = when (kind) {
        "reboot" -> tr("The server restarted")
        "ipchange" -> tr("The server's IP address changed")
        "oom" -> tr("Out of memory: %@ was stopped", detail)
        "gap" -> tr("Nothing was recorded before this")
        "svc" ->
            when (detail) {
                "start" -> tr("%@ started", portLabel(subject))
                "fail" -> tr("%@ failed", portLabel(subject))
                else -> tr("%@ stopped", portLabel(subject))
            }
        "pause" -> tr("%@ was paused", subject)
        "resume" -> tr("%@ has internet again", subject)
        else -> kind
    }
}

data class ConnectionReport(
    val now: Instant = Instant.now(), val from: Instant = Instant.now(),
    val devices: List<DeviceReport> = emptyList(),
    val issues: List<ReportIssue> = emptyList(),            // the server's
    val services: List<ServiceReport> = emptyList(),
    val events: List<ReportEvent> = emptyList(),
) {
    /** The server's own issues that also explain this device: a closed or stopped VPN it uses. */
    fun serverIssues(d: DeviceReport): List<ReportIssue> = issues.filter { i ->
        when (i.code) {
            "svcdown", "svcfail", "fwclosed" -> d.vpns.contains(i.values.firstOrNull() ?: "")
            "crl" -> d.vpns.contains("openvpn") || d.segments.isEmpty()
            "reboot", "ipchange", "notrecording", "since" -> true
            else -> false
        }
    }

    /** As text, to copy or share. */
    fun text(server: String, device: DeviceReport?, blocked: List<BlockedPeriod>, checked: Int): String {
        val l = mutableListOf<String>()
        val range = "${abbreviatedDateTime(from)} – ${abbreviatedDateTime(now)}"
        fun add(i: ReportIssue) { l.add("- " + (i.advice?.let { sentences(i.text, it) } ?: i.text)) }
        if (device != null) {
            l.add(tr("%@ on %@: %@", device.name, server, device.verdict.label))
            l.add(range)
            l.add(device.summary)
            if (device.reasons.isNotEmpty()) l.add(device.reasons.joinToString(clauseSep) { "${reportReason(it.code)}: ${it.count}" })
            (device.issues + serverIssues(device)).forEach { add(it) }
        } else {
            l.add(server)
            l.add(range)
            issues.forEach { add(it) }
            for (d in devices) l.add("${d.name}: ${d.verdict.label}. ${d.summary}")
        }
        val mine = blocked.filter { b -> device?.let { it.vpns.isEmpty() || it.vpns.contains(b.vpn) } ?: true }
        mine.forEach { l.add("- " + it.text) }
        if (checked > 0 && mine.isEmpty()) l.add(tr("No blocked VPN port was seen from this device's network."))
        return l.joinToString("\n")
    }

    companion object {
        /** From vpn-report show (and the FW lines vpn-sync report adds), or null if it isn't one. */
        fun parse(text: String): ConnectionReport? {
            var now = Instant.now()
            var from = Instant.now()
            val devices = mutableListOf<DeviceReport>()
            val issues = mutableListOf<ReportIssue>()
            val services = mutableListOf<ServiceReport>()
            val events = mutableListOf<ReportEvent>()
            var seen = false
            var done = false
            val index = mutableMapOf<String, Int>()
            for (line in text.split("\n").filter { it.isNotEmpty() }) {
                val f = line.split("\t")
                fun n(k: Int): Long = f.getOrNull(k)?.toLongOrNull() ?: 0
                fun date(k: Int): Instant = instantOf(n(k))
                val key = f.firstOrNull() ?: ""
                when {
                    key == "REPORT" && f.size >= 5 -> { now = date(1); from = date(2); seen = true }
                    key == "DEV" && f.size >= 10 -> {
                        index[f[1]] = devices.size
                        devices.add(DeviceReport(f[1], ReportVerdict.entries.firstOrNull { it.name == f[2] } ?: ReportVerdict.good,
                            n(3).toDouble(), n(4).toInt(), n(5).toInt(), n(6).toInt(), n(7).toDouble(), n(8).toInt(), n(9) == 1L))
                    }
                    key == "SEG" && f.size >= 7 -> {
                        val i = index[f[1]]
                        if (i != null) {
                            val seg = ReportSegment(f[2], date(3), date(4), f[5], if (f[6] == "-") null else f[6],
                                maxOf(1, f.getOrNull(7)?.toIntOrNull() ?: 1))
                            devices[i] = devices[i].copy(segments = devices[i].segments + seg)
                        }
                    }
                    key == "REASON" && f.size >= 4 -> {
                        val i = index[f[1]]
                        if (i != null) devices[i] = devices[i].copy(reasons = devices[i].reasons + ReasonCount(f[2], n(3).toInt()))
                    }
                    key == "ISSUE" && f.size >= 5 -> {
                        val x = ReportIssue(ReportIssue.Level.fromRaw(f[2]) ?: ReportIssue.Level.info, f[3], f.subList(4, f.size))
                        if (f[1] == "-") issues.add(x)
                        else index[f[1]]?.let { i -> devices[i] = devices[i].copy(issues = devices[i].issues + x) }
                    }
                    key == "SVC" && f.size >= 6 -> services.add(ServiceReport(f[1], n(2).toInt(), n(3).toInt(), n(4).toDouble(), f[5]))
                    key == "EV" && f.size >= 5 -> events.add(ReportEvent(date(1), f[2], f[3], f[4]))
                    key == "FW" && f.size >= 5 ->
                        if (f[4] == "closed") issues.add(0, ReportIssue(ReportIssue.Level.bad, "fwclosed", listOf(f[1], f[2], f[3])))
                    key == "END" -> done = true
                }
            }
            if (!(seen && done)) return null
            val sorted = devices.sortedWith(compareBy<DeviceReport>({ it.verdict.rank }, { it.name.lowercase() }))
            return ConnectionReport(now, from, sorted, issues, services, events)
        }
    }
}

/** "left", "timeout"… as people would say it. */
fun reportReason(code: String): String = when (code) {
    "open" -> tr("still connected")
    "left" -> tr("disconnected by the device")
    "closed" -> tr("connection closed")
    "timeout" -> tr("timed out")
    "reset" -> tr("connection reset")
    "tls" -> tr("TLS error")
    "replaced" -> tr("connected again")
    "server" -> tr("the VPN or server stopped")
    "quiet" -> tr("went quiet")
    "idle" -> tr("not in use any more")
    "loop" -> tr("kept reconnecting")
    else -> tr("reason unknown")
}

/** "once", "4 times" */
fun reportTimes(n: Int): String = if (n == 1) tr("once") else tr("%lld times", n)
fun reportTimes(n: Long): String = if (n == 1L) tr("once") else tr("%lld times", n)

/** "19 hr, 40 min", "52 min", "8 sec" */
fun reportSpan(s: Double): String {
    val t = maxOf(0.0, s).toLong()
    val zh = Strings.chinese
    fun unit(n: Long, en: String, zhName: String) = if (zh) "$n$zhName" else "$n $en"
    val parts = mutableListOf<String>()
    when {
        s < 60 -> parts.add(unit(t, "sec", "秒"))
        s < 3600 -> parts.add(unit(t / 60, "min", "分钟"))
        s < 86_400 -> {
            if (t / 3600 > 0) parts.add(unit(t / 3600, "hr", "小时"))
            if (t % 3600 / 60 > 0) parts.add(unit(t % 3600 / 60, "min", "分钟"))
        }
        else -> {
            if (t / 86_400 > 0) parts.add(unit(t / 86_400, if (t / 86_400 == 1L) "day" else "days", "天"))
            if (t % 86_400 / 3600 > 0) parts.add(unit(t % 86_400 / 3600, "hr", "小时"))
        }
    }
    // zeroFormattingBehavior is dropAll, but a span that is nothing at all still says so
    if (parts.isEmpty()) parts.add(unit(0, if (s < 60) "sec" else if (s < 3600) "min" else "hr", if (s < 60) "秒" else if (s < 3600) "分钟" else "小时"))
    return parts.joinToString(if (zh) "" else ", ")
}

// MARK: - From this device's own network

/** A time when a VPN port didn't answer from here while another port on the server did. */
data class BlockedPeriod(
    val vpn: String, val proto: String, val port: Int,
    val network: String,            // "Wi-Fi"
    val from: Instant, val to: Instant,
    val working: List<String>,      // the VPNs that answered
) {
    val id: String get() = "$vpn/$port/${from.epochSecondsD}"

    val text: String get() {
        val what = "${portLabel(vpn)} (${proto.uppercase()} $port)"
        val a = shortTime(from)
        val b = shortTime(to)
        val works = working.filter { it != "ssh" }.map { portLabel(it) }
        return if (works.isEmpty())
            tr("%@ to %@: %@ didn't answer from %@. It was probably blocked there.", a, b, what, network)
        else
            tr("%@ to %@: %@ didn't answer from %@. It was probably blocked there; %@ answered.", a, b, what, network, works.joinToString(listSep))
    }
}

/** One port in a blocking check, with how it answered: ok, silent, stopped or unchecked. */
data class ReachPort(val vpn: String, val proto: String, val port: Int, val state: String)

/**
 * The blocking checks of the last 7 days, one line each in a file on this device:
 *   <epoch> <network> <vpn,proto,port,ok|silent|stopped|unchecked;…>
 */
class ReachLog(val file: File) {
    data class Check(val time: Instant, val network: String, val ports: List<ReachPort>)

    fun append(r: ProbeReport, stopped: (String) -> Boolean) {
        file.absoluteFile.parentFile?.mkdirs()
        val lines = (if (file.exists()) file.readText().split("\n").filter { it.isNotEmpty() } else emptyList()).toMutableList()
        val cut = Instant.now().plusSeconds(-keep).epochSecondsD
        lines.removeAll { (swiftDouble(it.takeWhile { c -> c != '\t' }) ?: 0.0) < cut }
        lines.add(line(r, stopped))
        file.writeText(lines.joinToString("\n") + "\n")
        try {
            java.nio.file.Files.setPosixFilePermissions(file.toPath(), java.nio.file.attribute.PosixFilePermissions.fromString("rw-------"))
        } catch (e: Exception) {}       // (not on Windows)
    }

    fun checks(since: Instant): List<Check> {
        if (!file.exists()) return emptyList()
        return file.readText().split("\n").filter { it.isNotEmpty() }.mapNotNull { parse(it) }
            .filter { it.time >= since }.sortedBy { it.time }
    }

    companion object {
        const val keep: Double = 7 * 86_400.0

        /** A collision-free, filesystem-safe stem for a server name. */
        fun safeFileName(name: String): String {
            fun safe(c: String) = c.length == 1 && c[0].code < 128 && (c[0].isLetter() || c[0].isDigit() || c == "-" || c == "_")
            val chars = name.graphemes()
            val allSafe = name.isNotEmpty() && chars.all { safe(it) }
            if (allSafe) return name
            val prefix = chars.joinToString("") { if (safe(it)) it else "_" }
            val hex = name.toByteArray(Charsets.UTF_8).joinToString("") { "%02x".format(it.toInt() and 0xFF) }
            return "$prefix-$hex"
        }

        fun line(r: ProbeReport, stopped: (String) -> Boolean): String {
            val net = r.network.split('\t', '\n', ';', ',').joinToString(" ")
            val ports = r.probes.map { p ->
                val s = when (p.result) {
                    is ProbeResult.Answered -> "ok"
                    is ProbeResult.Failed -> "unchecked"
                    ProbeResult.NoAnswer, ProbeResult.Refused -> if (p.vpn != "ssh" && stopped(p.vpn)) "stopped" else "silent"
                }
                "${p.vpn},${p.proto},${p.port},$s"
            }
            return "${r.time.epochSecond}\t$net\t${ports.joinToString(";")}"
        }

        fun parse(line: String): Check? {
            val f = line.split("\t")
            if (f.size != 3) return null
            val t = swiftDouble(f[0]) ?: return null
            val ports = f[2].split(";").filter { it.isNotEmpty() }.mapNotNull { p ->
                val x = p.split(",").filter { it.isNotEmpty() }
                if (x.size != 4) return@mapNotNull null
                val n = x[2].toIntOrNull() ?: return@mapNotNull null
                ReachPort(x[0], x[1], n, x[3])
            }
            return Check(instantOf(t), f[1], ports)
        }

        /**
         * Silent in two checks in a row, at most 15 minutes apart on the same network, while something
         * else on the server answered: what the blocking alerts call blocked.
         */
        fun blocked(checks: List<Check>): List<BlockedPeriod> {
            class Open(var p: BlockedPeriod, var n: Int)
            val out = mutableListOf<BlockedPeriod>()
            val opened = mutableMapOf<String, Open>()
            fun close(k: String) { opened.remove(k)?.let { if (it.n >= 2) out.add(it.p) } }
            for (c in checks) {
                val ok = c.ports.filter { it.state == "ok" }.map { it.vpn }
                for (p in c.ports) {
                    if (p.vpn == "ssh") continue
                    val k = "${p.vpn}/${p.proto}/${p.port}"
                    val o = opened[k]
                    if (o != null && (o.p.network != c.network || c.time.secondsSince(o.p.to) > 900)) close(k)
                    if (p.state == "silent" && ok.isNotEmpty()) {
                        val o2 = opened[k]
                        if (o2 != null) {
                            o2.p = o2.p.copy(to = c.time, working = o2.p.working.filter { it in ok })
                            o2.n += 1
                        } else {
                            opened[k] = Open(BlockedPeriod(p.vpn, p.proto, p.port, c.network, c.time, c.time, ok.toSet().sorted()), 1)
                        }
                    } else if (p.state == "ok" || p.state == "stopped") close(k)
                }
            }
            for (k in opened.keys.toList()) close(k)
            return out.sortedBy { it.from }
        }
    }
}
