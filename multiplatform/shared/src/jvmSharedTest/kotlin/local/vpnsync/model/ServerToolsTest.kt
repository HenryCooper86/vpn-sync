package local.vpnsync.model

import java.time.Instant
import java.time.ZoneOffset
import java.time.ZonedDateTime
import kotlin.test.Test
import local.vpnsync.probe.PortProbe
import local.vpnsync.probe.ProbeReport
import local.vpnsync.probe.ProbeResult

/** Ports of the device kind, idle clock, upkeep, subscription, report and allowance tests in tests/test_shared.swift. */
class ServerToolsTest : ModelTest() {
    // MARK: kinds of device

    @Test fun deviceKinds() {
        for ((n, p, k) in listOf(
            Triple("tv", "android", DeviceKind.androidTV), Triple("pixel", "android", DeviceKind.androidPhone), Triple("galaxy-tab", "android", DeviceKind.tablet),
            Triple("my-ipad", "ios", DeviceKind.ipad), Triple("appletv", "ios", DeviceKind.appleTV), Triple("work-laptop", "win", DeviceKind.windows),
            Triple("nas", "linux", DeviceKind.linux), Triple("macbook-pro", "-", DeviceKind.mac), Triple("Matvey-android", "android", DeviceKind.androidPhone),
            Triple("Matvey-iphone", "ios", DeviceKind.iphone), Triple("SamsungTV", "android", DeviceKind.androidTV))) {
            check("$n on $p", DeviceKind.of(n, p), k)
        }
        for ((n, k) in listOf(
            "alex-iphone" to DeviceKind.iphone, "kids-tablet" to DeviceKind.tablet, "tab2" to DeviceKind.tablet, "stable" to DeviceKind.unknown,
            "living-room-tv" to DeviceKind.tv, "shield" to DeviceKind.androidTV, "imac" to DeviceKind.mac, "office-pc" to DeviceKind.windows,
            "pc1" to DeviceKind.windows, "chromebook" to DeviceKind.laptop, "ubuntu-box" to DeviceKind.linux, "phone2" to DeviceKind.phone,
            "router" to DeviceKind.unknown, "Tvrtko-phone" to DeviceKind.phone, "Matvey-laptop" to DeviceKind.laptop, "Mackenzie-phone" to DeviceKind.phone,
            "henrys-mac" to DeviceKind.mac, "MacBookAir" to DeviceKind.mac, "tv2" to DeviceKind.tv, "workmac" to DeviceKind.mac, "mymac" to DeviceKind.mac,
            "macair" to DeviceKind.mac, "imacpro" to DeviceKind.mac, "macvm" to DeviceKind.mac, "mymacbook" to DeviceKind.mac, "mac-mini" to DeviceKind.mac,
            "tvroom" to DeviceKind.tv, "tvstick" to DeviceKind.tv, "mitvbox" to DeviceKind.tv, "TVBedroom" to DeviceKind.tv, "tvos" to DeviceKind.tv,
            "LGTV" to DeviceKind.tv, "samsung-tv" to DeviceKind.tv)) {
            check(n, DeviceKind.of(n, null), k)
        }
        // what the Mac saved as the user's choice
        check("saved kinds", listOf("mac", "iphone", "ipad", "androidPhone", "androidTV", "appleTV", "windows", "linux", "laptop").all { DeviceKind.fromRaw(it) != null }, true)
        check("app", prettyClientApp("net.openvpn.connect.ios_3.7.4-7008"), "OpenVPN Connect 3.7.4"); check("no app", prettyClientApp("-"), null)
        check("prettyClientApp without underscore", prettyClientApp("net.openvpn.connect.ios"), "OpenVPN Connect")
        check("a Mac's app", prettyClientApp("OCmacOS_3.8.1-5790"), "OpenVPN Connect 3.8.1")
        check("another app", prettyClientApp("Tunnelblick"), "Tunnelblick")
        check("platforms", listOf("win", "mac", "ios", "android", "linux", "x").map { clientPlatformName(it) }, listOf("Windows", "macOS", "iOS", "Android", "Linux", "x"))
    }

    @Test fun utf8Pieces() {
        val text = "WG 客厅-tv 😀 ok\n"
        val bytes = text.toByteArray(Charsets.UTF_8)
        for (cut in 0..bytes.size) {          // split anywhere, even inside a character
            val p = UTF8Pieces()
            check("split at $cut", p.next(bytes.copyOfRange(0, cut)) + p.next(bytes.copyOfRange(cut, bytes.size)) + p.rest(), text)
        }
        val p = UTF8Pieces()
        check("one byte at a time", bytes.joinToString("") { p.next(byteArrayOf(it)) } + p.rest(), text)
        check("a damaged end", p.next(byteArrayOf(0x61, 0xE5.toByte(), 0xAE.toByte())) + p.rest(), "a�")
    }

    @Test fun formatting() {
        check("bytes", listOf(0L, 1L, 512L, 1024L, 1536L, 1_048_576L, 1_610_612_736L, 20L * 1_073_741_824).map { formatBytes(it) },
            listOf("0 B", "1 byte", "512 bytes", "1 KB", "2 KB", "1 MB", "1.5 GB", "20 GB"))
        check("names", parseNames("tv, laptop;phone，客厅、手机\n pad"), listOf("tv", "laptop", "phone", "客厅", "手机", "pad"))
        check("two sentences", sentences("One.", "Two."), "One. Two.")
        check("two sentences in Chinese", sentences("一。", "二。"), "一。二。")
        check("natural order", listOf("tv 10", "TV 2", "tv", "Zed", "ghost").sortedWith(standardOrder), listOf("ghost", "tv", "TV 2", "tv 10", "Zed"))
        check("the separators in English", listOf(listSep, clauseSep), listOf(", ", ", "))
        check("names in a list", listOf(joinNames(listOf("a")), joinNames(listOf("a", "b")), joinNames(listOf("a", "b", "c"))), listOf("a", "a and b", "a, b, and c"))
        check("a speed, below a kilobyte", formatRate(512.0), "512 B/s")
    }

    // MARK: idle auto-stop

    @Test fun idleClock() {
        val c = IdleClock()
        val t0 = Instant.ofEpochSecond(1_800_000_000)
        fun at(m: Double): Instant = t0.plusSeconds(m * 60)
        fun ask(m: Double, use: Double? = null, live: Double = -1.0, snap: Double? = null): Boolean =
            c.shouldStop("s", at(m), use?.let { at(it) }, at(live), at(snap ?: m), 2)
        fun every5(from: Double, to: Double, f: (Double) -> Boolean): Boolean = generateSequence(from) { it + 5 }.takeWhile { it <= to }.any { f(it) }
        check("the first look never stops", ask(0.0), false)
        check("idle, not long enough", every5(5.0, 100.0) { ask(it) }, false)
        check("2 hours of watching and no use", every5(105.0, 125.0) { ask(it) }, true)
        check("then the clock starts over", ask(130.0), false)
        check("a sleep longer than 10 minutes restarts it", ask(130.0 + 8 * 60, snap = 130.0 + 8 * 60 - 1), false)
        check("it didn't stop right after the sleep", ask(130.0 + 8 * 60 + 5), false)
        val d = IdleClock()
        fun ask2(m: Double, use: Double?, live: Double = -1.0): Boolean = d.shouldStop("s", at(m), use?.let { at(it) }, at(live), at(m), 1)
        ask2(0.0, null)
        check("use restarts the idle time", generateSequence(5.0) { it + 5 }.takeWhile { it <= 70 }.any { ask2(it, if (it >= 55) 55.0 else null) }, false)
        check("an hour after that use", generateSequence(75.0) { it + 5 }.takeWhile { it <= 130 }.any { ask2(it, 55.0) }, true)
        val e = IdleClock()
        e.shouldStop("s", at(0.0), null, at(-1.0), at(0.0), 1)
        check("a link that came back in between isn't continuous", e.shouldStop("s", at(70.0), null, at(65.0), at(70.0), 1), false)
        e.shouldStop("s", at(75.0), null, at(65.0), at(75.0), 1)
        e.lost("s")
        check("a lost link forgets", e.shouldStop("s", at(140.0), null, at(65.0), at(140.0), 1), false)
    }

    // MARK: upkeep

    @Test fun upkeep() {
        val k = ServerUpkeep.parse("REBOOT\t1\nSECURITY\t-\nUPTIME\t60\nUPDATE\txray\tXray\t1\t2\t1\nUPDATE\tsing-box\tsing-box\t1\t-\t0\n")!!
        check("upkeep", listOf(k.reboot, k.security == null, k.updates == 1, k.programs[1].latest == null, k.wantsAttention), listOf(true, true, true, true, true))
        check("upkeep from older tools", ServerUpkeep.parse("vpn-update: command not found") == null, true)
        check("its summary", k.summary, "Restart needed, 1 newer version, Server tools to update")
        val sec = SecurityInstall.parse("  server: fetching the package lists\nSECURED\t3\t1\nREBOOT\t1\n  3 security updates installed on tokyo\n")
        check("security updates installed", sec, SecurityInstall(3, 1, true))
        check("in words", listOf(sec?.text, SecurityInstall.parse("SECURED\t0\t0\nREBOOT\t0\n")?.text, SecurityInstall.parse("SECURED\t-\t-\n")?.text, SecurityInstall.parse("SECURED\t0\t2\n")?.text),
            listOf("3 security updates installed. 1 still waits. The server needs a restart to finish.", "No security updates to install.", "The security updates are installed.", "No security update was installed. 2 still wait."))
        check("nothing said, nothing known", SecurityInstall.parse("vpn-update: the system is installing packages itself right now") == null, true)
        val small = ServerUpkeep.parse("REBOOT\t0\nTOOLS\t${ServerTools.version}\nMEMORY\t431104000\t0\n")!!
        check("a small server without swap", listOf(small.shortOfMemory, small.memoryText?.contains("411") == true, small.wantsAttention), listOf(true, true, false))
        check("with swap, or enough memory, or tools that don't say", listOf(ServerUpkeep.parse("REBOOT\t0\nMEMORY\t431104000\t1073737728\n")!!.shortOfMemory,
            ServerUpkeep.parse("REBOOT\t0\nMEMORY\t2032041984\t0\n")!!.shortOfMemory, ServerUpkeep.parse("REBOOT\t0\n")!!.shortOfMemory,
            ServerUpkeep.parse("REBOOT\t0\nMEMORY\t-\t-\n")!!.memoryText == null), listOf(false, false, false, true))
        val live = ServerUpkeep.live(listOf("UPKEEP", "0", "-", "0", ServerTools.version))!!
        check("the live numbers keep what a reading said of the memory", listOf(live.shortOfMemory, live.with(small).shortOfMemory, live.with(small).memoryText == small.memoryText, live.with(null).shortOfMemory),
            listOf(false, true, true, false))
        // the stream still says what was there before Install; the reading after it says it's done, and a restart
        val stale = ServerUpkeep.live(listOf("UPKEEP", "0", "1", "0", ServerTools.version))!!
        val after = ServerUpkeep.parse("REBOOT\t1\nSECURITY\t0\nUPTIME\t60\n")!!
        val t0 = Long.MAX_VALUE - 2; val t1 = t0 + 5          // (nanoTime may go past the largest Long)
        val shown = listOf(ServerUpkeep.newest(stale, t0, after, t1), ServerUpkeep.newest(stale, t1, after, t0),
            ServerUpkeep.newest(null, null, after, t0), ServerUpkeep.newest(stale, t0, null, null))
        check("after Install, the reading until the stream says it again", shown.map { listOf(it?.security, if (it?.reboot == true) 1 else 0, it?.uptime?.toInt()) },
            listOf(listOf(0, 1, 60), listOf(1, 0, 60), listOf(0, 1, 60), listOf(1, 0, null)))
        check("the swap file has a name here", listOf(AddonText.name("swap", "x"), AddonText.name("mine", "Mine")), listOf("Swap file", "Mine"))
        check("live upkeep", ServerUpkeep.live(listOf("UPKEEP", "0", "3", "1")), ServerUpkeep(reboot = false, security = 3, updates = 1, tools = ""))
        // one that fixes a security hole (server tools from 1.12.0 on say which)
        val hole = ServerUpkeep.parse("REBOOT\t0\nTOOLS\t${ServerTools.version}\nUPDATE\txray\tXray\t26.10.2\t26.10.31\t1\turgent\nUPDATE\tsing-box\tsing-box\t1\t2\t1\nUPDATE\tx\tX\t2\t2\t0\turgent\n")!!
        check("an urgent update", listOf(hole.programs.map { it.urgent }, hole.urgent, hole.updates, hole.summary), listOf(listOf(true, false, false), 1, 2, "Urgent update, 1 newer version"))
        check("an urgent update, live", listOf("1", "0", "-").map { ServerUpkeep.live(listOf("UPKEEP", "0", "-", "1", ServerTools.version, it))!!.summary }, listOf("Urgent update", "1 newer version", "1 newer version"))
        check("with the tools' version", ServerUpkeep.live(listOf("UPKEEP", "0", "-", "0", ServerTools.version))!!.wantsAttention, false)
        check("older tools want attention", ServerUpkeep.live(listOf("UPKEEP", "0", "-", "0", "1.1.9"))!!.toolsState, ServerTools.State.older)
        check("tools that don't say are older", listOf(ServerUpkeep.live(listOf("UPKEEP", "0", "-", "0", "-"))!!.toolsState, ServerUpkeep.parse("REBOOT\t0\n")!!.toolsState),
            listOf(ServerTools.State.older, ServerTools.State.older))
        check("not asked, not said", ServerUpkeep.parse("UPDATE\txray\tXray\t1\t2\t1\n")!!.tools == null, true)
        check("asked", ServerUpkeep.parse("REBOOT\t0\nTOOLS\t${ServerTools.version}\n")!!.toolsText == null, true)
        for ((a, b, want) in listOf(Triple("1.2", "1.2.0", ServerTools.State.current), Triple("1.10.0", "1.9.9", ServerTools.State.newer),
                Triple("1.9.9", "1.10", ServerTools.State.older), Triple("", "0.1", ServerTools.State.older), Triple("2", "1.9", ServerTools.State.newer))) {
            check("$a against $b", ServerTools.state(a, b), want)
        }
        check("newer tools ask for the app", ServerUpkeep.live(listOf("UPKEEP", "0", "-", "0", "99.0"))!!.toolsText?.contains("99.0"), true)
        check("ssh port", listOf(SSHPort.parse("x\nSSHPORT\ton\t8447") == SSHPortAnswer(8447), SSHPort.parse("SSHPORT\toff") == SSHPortAnswer(null), SSHPort.parse("no") == null), listOf(true, true, true))
        val h = NetworkHistory.parse("HERE\t203.0.113.0\nNET\t203.0.113.0\twireguard\t5\t4\t900\t100\tcuts\nNET\t203.0.113.0\topenvpn\t3\t0\t900\t90\tworks\nNET\t198.51.100.0\twireguard\t1\t0\t9\t200\tfew\nNET\tx\ty\t1\t1\t1\t1\tnew\nEND\n")!!
        check("networks, newest first", h.networks.map { it.name }, listOf("198.51.100.0", "203.0.113.0"))
        check("advice only where one is cut", listOf(h.advice("203.0.113.0") != null, h.advice("198.51.100.0") == null), listOf(true, true))
        check("its words", h.advice("203.0.113.0"), "WireGuard connects on this network and then goes silent: it's probably blocked here. OpenVPN works.")
        check("half an answer", NetworkHistory.parse("HERE\t-\nNET\ta\tb\t1\t1\t1\t1\tworks\n") == null, true)
        check("a row says what it found", h.rows[0].text, "connects, then goes silent (4 of 5 times)")
        check("setup links", listOf(SetupLink.address("  trying x ok\n" + DemoData.setupLink("tv", "Tokyo")) != null,
            SetupLink.address("https://1.2.3.4:8446/s/" + "a".repeat(43)) == null), listOf(true, true))
        check("the demo's answers", listOf(ServerUpkeep.parse(DemoData.upkeep().joinToString("\n")) != null, NetworkHistory.parse(DemoData.networks().joinToString("\n")) != null), listOf(true, true))
        check("SetupLink.invite", SetupLink.invite("INVITE\tphone\t1800000000\t0\n", "phone")?.opened == null, true)
        check("SetupLink.invite with a time it was opened", SetupLink.invite("INVITE\tphone\t1800000000\t1799999000\n", "phone")?.opened, Instant.ofEpochSecond(1799999000))
        check("ServerUpkeep.updatedPrograms", ServerUpkeep.updatedPrograms("server: UPDATED\txray\t1.0\t2.0\n").map { it.new }, listOf("2.0"))
    }

    // MARK: subscriptions

    @Test fun subscriptions() {
        val now = Instant.ofEpochSecond(1_000_000)
        val on = Subscription.parse("  trying 203.0.113.1  ok\nSUB\ton\t8446\t203.0.113.1\t1600000\n")!!
        check("on", listOf(on.on, on.certificateProblem(now) == null), listOf(true, true))
        check("off", Subscription.parse("SUB\toff\n"), Subscription())
        check("neither", Subscription.parse("vpn-sync: can't reach tokyo\n") == null, true)
        check("no certificate", Subscription.parse("SUB\ton\t8446\t203.0.113.1\t0")!!.certificateProblem(now) != null, true)
        check("ended", Subscription(true, now).certificateProblem(now) != null, true)
        check("ends soon", Subscription(true, now.plusSeconds(3600)).certificateProblem(now) != null, true)
        check("off has no problem", Subscription().certificateProblem(now) == null, true)
        val a = "https://203.0.113.1:8446/s/" + "aB3_-x9".repeat(6) + "z"
        check("address", Subscription.address("  trying 203.0.113.1  ok\n$a\n"), a)
        check("with dynamic DNS, a name", Subscription.address("https://tokyo.duckdns.org:8446/s/" + "a".repeat(43)) != null, true)
        check("another address isn't one", listOf(Subscription.address("https://evil@example:8446/s/" + "a".repeat(43)) == null,
            Subscription.address("https://203.0.113.1:8446/s/short") == null, Subscription.address("see $a") == null), listOf(true, true, true))
        check("the demo's are addresses", Subscription.address(DemoData.subscription("link", "tv", "Tokyo").joinToString("")) != null, true)
        check("and change", DemoData.subscription("link", "tv", "Tokyo") == DemoData.subscription("rotate", "tv", "Tokyo"), false)
        check("no links for a device", Subscription.noLinksText("tv", "Tokyo").startsWith("tv has no Reality"), true)
    }

    // MARK: the report's timeline

    @Test fun report() {
        val a = Instant.ofEpochSecond(0)
        val z = Instant.ofEpochSecond(100)
        val s = TimelineScale(a, z, 200.0)
        check("half way", s.x(Instant.ofEpochSecond(50)), 100.0)
        check("clamped", listOf(s.x(Instant.ofEpochSecond(-5)), s.x(Instant.ofEpochSecond(500))), listOf(0.0, 200.0))
        check("never invisible", s.span(a, a, 2.0).width, 2.0)
        check("no range", TimelineScale(a, a, 200.0).x(a), 0.0)
        check("axis", TimelineScale.axis(a, z).size, 5)
        check("marks", listOf(ReportVerdict.unstable.mark, ReportIssue(ReportIssue.Level.bad, "x", emptyList()).mark), listOf(ReportMark.warning, ReportMark.problem))
        check("said for the icon", listOf(ReportMark.problem.spoken, ReportMark.warning.spoken, ReportMark.good.spoken), listOf("Problem", "Warning", null))
    }

    @Test fun demoReport() {
        val now = Instant.ofEpochSecond(1_800_000_000)
        val r = ConnectionReport.parse(DemoData.report("Tokyo", now).joinToString("\n"))
        check("the demo's report is one", r != null, true)
        check("problems first, then the rest by name", r!!.devices.map { it.verdict }.let { v -> v == v.sortedBy { it.rank } }, true)
        check("an unstable device", r.devices.count { it.verdict == ReportVerdict.unstable }, 1)
        check("its issues, in words", r.devices.first { it.verdict == ReportVerdict.unstable }.issues.map { it.text },
            listOf("The connection was interrupted 4 times and came back within 10 minutes.", "OpenVPN timed out 4 times: the device lost its network, or the connection was dropped on the way.",
                "It was dropped once because its VPN or the server stopped.", "In use from up to 3 places at once."))
        check("one that is paused", r.devices.single { it.verdict == ReportVerdict.paused }.issues.map { it.text }, listOf("It was paused at its monthly limit."))
        check("a device with no drops", DeviceReport("x", ReportVerdict.good, 3600.0, 0, 0, 0, 0.0, 1, true, listOf(ReportSegment("openvpn", now, now, "open", null))).summary, "Online 1 hr, no drops.")
        check("not connected", DeviceReport("x", ReportVerdict.unused, 0.0, 0, 0, 0, 0.0, 0, false).summary, "Not connected in this time.")
        check("no report from nothing", ConnectionReport.parse("REPORT\t1\t1\t1\t1\n") == null, true)
        check("spans", listOf(reportSpan(8.0), reportSpan(52 * 60.0), reportSpan(19 * 3600.0 + 40 * 60), reportSpan(2 * 86400.0 + 3 * 3600)), listOf("8 sec", "52 min", "19 hr, 40 min", "2 days, 3 hr"))
        check("times", listOf(reportTimes(1), reportTimes(4)), listOf("once", "4 times"))
        check("a service", ServiceReport("openvpn", 1, 0, 120.0, "active").text, "running, restarted once, down for 2 min")
        check("an event", ReportEvent(now, "svc", "openvpn", "stop").text, "OpenVPN stopped")
    }

    @Test fun blockedAndChecks() {
        val checks = DemoReport.checks("Tokyo", Instant.ofEpochSecond(1_800_000_000))
        check("a check every 5 minutes", checks.size, 192)
        val blocked = ReachLog.blocked(checks)
        check("OpenVPN was blocked once", blocked.map { it.vpn }, listOf("openvpn"))
        check("from the first silent check to the last one", blocked[0].to.secondsSince(blocked[0].from), 45 * 60.0)
        check("while WireGuard answered", blocked[0].working, listOf("wireguard"))
        check("and a server that is fine has none", ReachLog.blocked(DemoReport.checks("Frankfurt", Instant.ofEpochSecond(1_800_000_000))).isEmpty(), true)
        check("no checks for an unknown server", DemoReport.checks("Nowhere").isEmpty(), true)
        val line = ReachLog.line(ProbeReport(listOf(
            PortProbe("openvpn", "tcp", 443, ProbeResult.NoAnswer), PortProbe("wireguard", "udp", 51820, ProbeResult.Answered(20)), PortProbe("reality", "tcp", 8443, ProbeResult.Refused)
        ), "Wi-Fi", Instant.ofEpochSecond(1_800_000_000))) { it == "reality" }
        check("a line of the log", line, "1800000000\tWi-Fi\topenvpn,tcp,443,silent;wireguard,udp,51820,ok;reality,tcp,8443,stopped")
        val parsed = ReachLog.parse(line)!!
        check("and back", listOf(parsed.network, parsed.ports.size, parsed.ports[2].state), listOf("Wi-Fi", 3, "stopped"))
        check("a line that isn't one", ReachLog.parse("x\ty"), null)
        check("ReachLog.safeFileName", listOf(ReachLog.safeFileName("Tokyo-1") == "Tokyo-1", !ReachLog.safeFileName("../a/b").contains("/")), listOf(true, true))
        check("a name with Chinese in it", ReachLog.safeFileName("东京"), "__-e4b89ce4baac")
        val dir = java.nio.file.Files.createTempDirectory("reach").toFile()
        val log = ReachLog(java.io.File(dir, "a/Tokyo.log"))
        log.append(ProbeReport(listOf(PortProbe("openvpn", "tcp", 443, ProbeResult.Answered(20))), "Wi-Fi")) { false }
        check("the log keeps what it was given", log.checks(Instant.now().plusSeconds(-60.0)).map { it.network }, listOf("Wi-Fi"))
        dir.deleteRecursively()
    }

    // MARK: data allowance

    @Test fun allowance() {
        val allowOver = DataAllowance.fromKv(mapOf("ALLOWANCE_GB" to "100", "IN" to "60000000000", "OUT" to "80000000000", "RATE" to "1000", "MONTH_END" to "1800000000"),
            Instant.ofEpochSecond(1_799_000_000))!!
        check("DataAllowance barMetrics scales over 100%", allowOver.barMetrics.scale > 1.0 && allowOver.barMetrics.usedFraction <= 1.0, true)
        check("over the allowance", allowOver.level, DataAllowance.Level.over)
        // Daily budget pace (Dec has 31 days -> 310 GiB / 31 == 10 GiB/day)
        val dec = Instant.ofEpochSecond(1_796_515_200) // 2026-12-06 UTC
        val allowDec = DataAllowance(310.0, 0, 0, 0, DataAllowance.month(dec).second, dec)
        check("DataAllowance.dailyBudget divides by month days", Math.round(allowDec.dailyBudget), (10 * DataAllowance.gib).toLong())
        check("the month's key", allowDec.monthKey, "2026-12")
        // UTC month end stays Jan 1 across all timezones
        val jan1 = ZonedDateTime.of(2027, 1, 1, 0, 0, 0, 0, ZoneOffset.UTC).toInstant()
        val allow = DataAllowance(1000.0, 0, 0, 0, jan1, jan1.plusSeconds(-86400))
        inZones { check("endText is UTC day", allow.endText.contains("1") && !allow.endText.contains("31"), true) }
        check("endText", allow.endText, "Jan 1")
        check("what is missing in the lines", DataAllowance.fromKv(mapOf("ALLOWANCE_GB" to "100")), null)
        check("only data out counts", DataAllowance.fromKv(mapOf("ALLOWANCE_GB" to "100", "IN" to "5", "OUT" to "3", "RATE" to "0", "MONTH_END" to "1800000000", "COUNTS" to "out"))!!.used, 3L)
        check("its words", allowDec.summary, "0 B of 310 GB used this month (0%). At this rate about 0 B by Jan 1.")
        val hourly = DataAllowance.from(100.0, listOf(Instant.ofEpochSecond(1_796_515_000) to 100.0), listOf(Instant.ofEpochSecond(1_796_515_000) to 50.0), dec)
        check("from hourly sums", listOf(hourly.inBytes, hourly.outBytes), listOf(100L, 50L))
    }
}
