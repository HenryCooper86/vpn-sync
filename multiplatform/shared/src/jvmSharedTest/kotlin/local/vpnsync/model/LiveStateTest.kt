package local.vpnsync.model

import java.time.Instant
import kotlin.test.Test

/** Ports of liveState(), sameAsTheCommand() and portRangeAndHelpers() in tests/test_shared.swift (live view part). */
class LiveStateTest : ModelTest() {
    companion object {
        const val t0 = 1_800_000_000L

        /** A snapshot `dt` seconds in, from lines ("WG phone …" with spaces for tabs). */
        fun snap(dt: Int, lines: List<String> = emptyList()): ServerSnapshot {
            val p = SnapshotParser()
            var out: ServerSnapshot? = null
            for (l in listOf("SNAPSHOT ${t0 + dt}") + lines + "END") p.feed(l.replace(" ", "\t"))?.let { out = it }
            return out!!
        }
        fun wg(n: String, down: Long, hs: Long): String = "WG $n 1.2.3.4 10.7.0.2 0 $down ${t0 + hs} 5000"
        fun ovpn(n: String, down: Long, up: Long = 0): String = "OVPN $n 5.6.7.8 10.8.0.2 $up $down $t0 6000"
        fun file(dt: Int): String = "OVPNTIME ${t0 + dt}"
        fun words(e: List<LiveEvent>): List<String> = e.map { "${it.device} ${it.vpn} ${if (it.connected) "connected" else "disconnected"}" }
    }

    /** One stream of snapshots, and what it adds up to: the same as vpn-sync events and vpn-sync live. */
    @Test fun sameAsTheCommand() {
        val stream = parity("live.txt").readText()
        val expected = parity("live-expected.txt").readText()
        val p = SnapshotParser()
        val s = LiveState()
        val said = mutableListOf("events")
        val online = mutableListOf("online")
        for (l in stream.split("\n").filter { it.isNotEmpty() }) {
            val snap = p.feed(l) ?: continue
            said += s.apply(snap).map { "${it.device} ${if (it.connected) "connected" else "disconnected"} ${it.vpn}" }
            online.add(s.onlineNames.sorted().joinToString(" "))
        }
        check("the same as vpn-sync events and live", said + online, expected.split("\n").filter { it.isNotEmpty() && !it.startsWith("#") })

        // a speed as text, in both units
        fun lines(n: String): List<List<String>> =
            parity(n).readText().split("\n").filter { it.isNotEmpty() && !it.startsWith("#") }.map { it.split("\t") }
        val rates = lines("rates.txt")
        check("tests/parity/rates.txt is there", rates.size > 30, true)
        for ((unit, column) in listOf("bytes" to 1, "bits" to 2)) {
            rateUnit = unit
            check("speeds in $unit, the same as vpn-sync live", rates.map { formatRate(swiftDouble(it[0]) ?: -1.0) }, rates.map { it[column] })
        }
        rateUnit = "bytes"
        // what a device is, from what its OpenVPN app said and its name
        val kinds = lines("kinds.txt")
        check("tests/parity/kinds.txt is there", kinds.size > 40, true)
        check("what a device is, the same as vpn-sync",
            kinds.map { DeviceKind.of(it[0], if (it[1] == "-") null else it[1]).rawValue }, lines("kinds-expected.txt").map { it[0] })
    }

    @Test fun liveState() {
        // on both VPNs: WireGuard's speed is live, OpenVPN's only moves with its file and is kept between
        var s = LiveState()
        check("the first snapshot is no event", s.apply(snap(0, listOf(file(0), ovpn("phone", 1000), wg("phone", 0, 0)))).size, 0)
        check("no speed from one snapshot", s.rates["phone"]?.down, null)
        s.apply(snap(3, listOf(file(0), ovpn("phone", 1000), wg("phone", 3000, 0))))
        check("WireGuard alone", s.rates["phone"]?.down, 1000.0)
        s.apply(snap(60, listOf(file(60), ovpn("phone", 7000), wg("phone", 60_000, 0))))
        check("both added up", s.rates["phone"]?.down, 1000.0 + 100)
        for (i in 1..5) {
            s.apply(snap(60 + 3 * i, listOf(file(60), ovpn("phone", 7000), wg("phone", 60_000L + 3000 * i, 60))))
            check("and not again each time $i", s.rates["phone"]?.down, 1000.0 + 100)
        }
        s.apply(snap(78, listOf(file(60), wg("phone", 78_000, 60))))
        check("gone from OpenVPN", s.rates["phone"]?.down, 1000.0)
        val x = LiveState()
        x.apply(snap(0, listOf(file(0), ovpn("tv", 0, up = 0)))); x.apply(snap(60, listOf(file(60), ovpn("tv", 0, up = 600))))
        check("upload is what the server received", x.rates["tv"]?.up, 10.0)
        s.apply(snap(81, listOf(file(60), wg("phone", 10, 60))))
        check("a counter that starts over has no speed", s.rates["phone"] == null, true)

        // WireGuard ageing out
        s = LiveState()
        var seen = s.apply(snap(0, listOf(wg("phone", 0, -1000))))
        seen += s.apply(snap(3, listOf(wg("phone", 0, 2))))
        for (dt in 6 until 400 step 3) seen += s.apply(snap(dt, listOf(wg("phone", 0, 2))))
        check("connects and ages out", words(seen), listOf("phone WireGuard connected", "phone WireGuard disconnected"))
        check("offline then", s.onlineNames.isEmpty(), true)
        check("after 3 minutes", seen.lastOrNull()?.time, Instant.ofEpochSecond(t0 + 183))

        // the app was in the background: what changed meanwhile is no event and no speed
        s = LiveState()
        s.apply(snap(0, listOf(file(0), ovpn("tv", 0), wg("phone", 0, 0))))
        s.apply(snap(3, listOf(file(0), ovpn("tv", 0), wg("phone", 3000, 0), "EVENT ${t0 + 3} openvpn tv disconnected 5.6.7.8")))
        check("the log is ahead of the file", s.ovpn.isEmpty(), true)
        s.newBaseline()
        check("shown until the next one", s.isOnline("phone"), true)
        check("no event after it", s.apply(snap(4000, listOf(file(3990), ovpn("tv", 9000), wg("laptop", 5_000_000, 3990)))).size, 0)
        check("no speed after it", s.rates.isEmpty(), true)
        check("the file counts again", s.onlineNames, setOf("tv", "laptop"))
        check("events go on from there", words(s.apply(snap(4003, listOf(file(3990), wg("laptop", 5_000_300, 3990), wg("phone", 1, 4002))))), listOf("phone WireGuard connected"))
        check("and speeds", s.rates["laptop"]?.down, 100.0)
        s = LiveState(); s.apply(snap(0, listOf(file(0), "EVENT $t0 openvpn tv connected 5.6.7.8"))); s.newBaseline()
        check("a short pause keeps what the log said", s.copy().let { y -> y.apply(snap(6, listOf(file(0)))); y.isOnline("tv") }, true)
        // without one (a dropped stream), a device that left meanwhile is reported
        s = LiveState(); s.apply(snap(0, listOf(wg("phone", 0, 0))))
        check("a gap alone isn't a baseline", words(s.apply(snap(600, listOf(wg("phone", 0, 0))))), listOf("phone WireGuard disconnected"))

        // OpenVPN's log: instant, once, until the file is newer
        s = LiveState(); s.apply(snap(0, listOf(file(0))))
        check("logged twice, told once", words(s.apply(snap(3, listOf(file(0), "EVENT ${t0 + 2} openvpn tv connected 5.6.7.8", "EVENT ${t0 + 3} openvpn tv connected 5.6.7.8")))), listOf("tv OpenVPN connected"))
        check("online before the file says so", s.ovpn["tv"]?.realIP, "5.6.7.8")
        s.apply(snap(63, listOf(file(60))))
        check("the newer file wins", s.isOnline("tv"), false)

        // the parser
        val r = snap(1, listOf("USAGEAT $t0 2026-11-30", "EXPIRY tv 2026-12-31", "ADDON hysteria2 vpn Hysteria2", "HEALTH 5 1 2 3 4 0.5", "PORT ssh tcp 22",
            "DEVINFO tv android -", "DAY 2026-11-30 1 2", "TOTALS eth0 1 2 3 4"))
        check("expiry in the stream", r.usage?.expiry, mapOf("tv" to "2026-12-31"))
        check("the rest", listOf(r.addons.size, r.health?.cpu ?: 0, r.ports.size, r.devInfo.size, r.days.size, (r.totals?.monthTx ?: 0).toInt()), listOf(1, 5, 1, 1, 1, 4))
        check("no time in the line: now", Math.abs(snap(-t0.toInt()).time.secondsSince(Instant.now())) < 60, true)
    }

    @Test fun portRangeAndHelpers() {
        val sp = SnapshotParser()
        var snap: ServerSnapshot? = null
        for (line in listOf("SNAPSHOT\t1000", "PORT\thysteria2\tudp\t8444", "PORTRANGE\thysteria2\tudp\t20000\t50000", "END")) {
            sp.feed(line)?.let { snap = it }
        }
        val ports = snap?.ports ?: emptyList()
        check("SnapshotParser parses PORTRANGE", ports.size, 2)
        check("ServerPort.text formats port + range", ports.text("hysteria2"), "UDP 8444, 20000-50000")
        check("ServerPort.parse matches SnapshotParser", ServerPort.parse("PORT\thysteria2\tudp\t8444\nPORTRANGE\thysteria2\tudp\t20000\t50000\n"), ports)
        check("a port nobody listens on", ports.text("openvpn"), null)

        // LinkQualityPoint + NETQ + HOUR SnapshotParser + TrafficExport
        val sp2 = SnapshotParser()
        var snap2: ServerSnapshot? = null
        for (line in listOf("SNAPSHOT\t2000", "NETQ\t1000\t25\t4", "USAGEAT\t2000\t2026-12-06", "USAGE\ttv\t500\t200\t5000\t2000", "HOUR\t21\t400\t100", "END")) {
            sp2.feed(line)?.let { snap2 = it }
        }
        check("SnapshotParser parses NETQ", snap2?.netCounters, NetCounters(1000, 25, 4))
        val lq = LinkQualityPoint.between(NetCounters(1000, 25, 4), NetCounters(1500, 35, 5), Instant.now())
        check("LinkQualityPoint computes 2.0% retransmits", lq?.retransmitPct, 2.0)
        check("counters that went back have no quality", LinkQualityPoint.between(NetCounters(1500, 35, 5), NetCounters(1000, 25, 4), Instant.now()), null)
        check("UsageState parses HOUR bucket 21", snap2?.usage?.hourly?.get(21)?.total, 500L)
        val csvOut = TrafficExport.csv("Tokyo", listOf(DayTraffic("2026-12-06", 1000, 500)), snap2?.usage)
        check("TrafficExport.csv includes device, hour, and day",
            listOf(csvOut.contains("tv,,500,200,700"), csvOut.contains("21:00,400,100,500"), csvOut.contains("2026-12-06,1000,500,1500")), listOf(true, true, true))
        val jsonOut = TrafficExport.json("Tokyo", listOf(DayTraffic("2026-12-06", 1000, 500)), snap2?.usage)
        val parsed = kotlinx.serialization.json.Json.parseToJsonElement(jsonOut) as kotlinx.serialization.json.JsonObject
        check("TrafficExport.json is valid JSON", parsed["server"].toString(), "\"Tokyo\"")
        check("with its days", (parsed["daily"] as kotlinx.serialization.json.JsonArray).size, 1)
    }

    @Test fun healthAndAddons() {
        check("memory and disk warnings", ServerHealth(5, 95, 100, 10, 100, 0.5).warnings, listOf("memory is 95% used"))
        check("nothing low", ServerHealth(5, 50, 100, 10, 100, 0.5).warnings, emptyList())
        check("a port's label", listOf(portLabel("wireguard"), portLabel("hysteria2"), portLabel("mine")), listOf("WireGuard", "Hysteria2", "mine"))
        check("an address with a port", listOf(addressWithPort("203.0.113.5", 51234), addressWithPort("2001:db8::5", 51234), addressWithPort("1.2.3.4", null)),
            listOf("203.0.113.5:51234", "[2001:db8::5]:51234", "1.2.3.4"))
    }
}
