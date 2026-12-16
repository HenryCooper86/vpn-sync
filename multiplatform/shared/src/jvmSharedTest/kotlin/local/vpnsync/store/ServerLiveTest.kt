package local.vpnsync.store

import kotlin.test.Test
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import local.vpnsync.model.DemoAnswers
import local.vpnsync.model.Profiles
import local.vpnsync.model.SSHError
import local.vpnsync.model.check
import local.vpnsync.probe.PortProbe
import local.vpnsync.probe.ProbeReport
import local.vpnsync.probe.ProbeResult

/** A server, live: the vpn-status stream, a dropped connection, checks; and the made-up servers. */
class ServerLiveTest : StoreTest() {
    private val t0 = start.epochSecond

    /** One vpn-status snapshot `dt` seconds in: tv on WireGuard with `rx` bytes so far. */
    private fun snapshot(dt: Long, rx: Long, full: Boolean = false): List<String> = buildList {
        add("SNAPSHOT\t${t0 + dt}")
        add("SERVICE\twireguard\tactive\t${t0 - 3600}")
        add("SERVICE\topenvpn\tactive\t${t0 - 3600}")
        add("SERVICE\treality\tmissing\t0")
        add("WG\ttv\t203.0.113.7\t10.7.0.2\t$rx\t1000\t${t0 + dt - 10}\t51000")
        if (full) {
            add("PORT\twireguard\tudp\t51820")
            add("PORT\tssh\ttcp\t22")
            add("USAGEAT\t${t0 + dt}\t2026-12-07")
            add("LABEL\ttv\tLiving room TV")
        }
        add("END")
    }

    @Test fun appliesTheStreamAndComesBackAfterADrop() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo")))
        val live = s.live["Tokyo"]!!
        live.start(); runCurrent()
        check("connecting, then streaming", connector.opened.size, 1)
        val c = connector.opened[0]
        check("the watch, with sudo", c.runs.firstOrNull { it.contains("vpn-status") }, "sudo -n /usr/local/sbin/vpn-status --watch 3")
        snapshot(0, 1_000, full = true).forEach { c.stream.trySend(it) }
        runCurrent()
        check("live", live.link, ServerLive.Link.Live)
        check("who's online", live.onlineNames, setOf("tv"))
        check("its label", live.title("tv"), "Living room TV")
        check("the VPNs it has", live.vpns.map { it.first }, listOf("openvpn", "wireguard"))
        check("the ports, kept for later", ServerLive.cachedPorts(platform.prefs, "Tokyo").map { it.port }, listOf(51820, 22))
        check("how it's connected", live.via("tv"), "WireGuard from 203.0.113.7:51000")
        snapshot(3, 301_000).forEach { c.stream.trySend(it) }
        runCurrent()
        check("its speed", live.rates["tv"]?.up, 100_000.0)
        check("the speed line", live.history.size, 2)
        check("the device's own line", live.deviceHistory["tv"]?.size, 2)
        check("all servers' speed", s.totalUp, 100_000.0)
        check("online everywhere", s.onlineEverywhere, 1)

        // the connection drops: it says so, and tries again 2 seconds later
        c.drop(SSHError.Closed)
        runCurrent()
        check("retrying", live.link, ServerLive.Link.Retrying("The connection closed."))
        advanceTimeBy(2_100); runCurrent()
        check("a new connection", connector.opened.size, 2)
        val c2 = connector.opened[1]
        snapshot(9, 900_000).forEach { c2.stream.trySend(it) }
        runCurrent()
        check("live again", live.link, ServerLive.Link.Live)
        check("what was seen stays", live.history.size, 3)

        // a stream that goes silent on a server with no second port: the advice for that
        c2.drop(SSHError.Timeout)
        runCurrent()
        check("the timeout's advice", live.link, ServerLive.Link.Retrying("Port 22 timed out — turn on VPN or enable 2nd SSH port."))
        live.stop()
        check("off", live.link, ServerLive.Link.Off)
    }

    @Test fun checkProfilesRemembersTheFingerprints() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo")))
        val live = s.live["Tokyo"]!!
        connector.answers["vpn-endpoint-sync --dry-run"] = ok("public IP is 198.51.100.5; 2 file(s)\nENDPOINT=198.51.100.5\n")
        connector.answers["--hashes"] = ok("FILE\ttv\twireguard\taa\nFILE\tpc\topenvpn\tbb\n")
        live.check()
        val first = live.lastCheck!!
        check("the first check", listOf(first.firstCheck, first.staleFiles, first.ip), listOf(true, 2, "198.51.100.5"))
        check("the IP is the server's address now", s.server("Tokyo")?.lastIP, "198.51.100.5")
        connector.answers["--hashes"] = ok("FILE\ttv\twireguard\tcc\nFILE\tnew\twireguard\tdd\n")
        live.check()
        val second = live.lastCheck!!
        check("what changed", listOf(second.added, second.removed, second.updated.map { it.name }), listOf(listOf("new"), listOf("pc"), listOf("tv")))
        check("changed", second.changed, true)
    }

    @Test fun theBlockingCheckIsRecorded() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo", lastIP = "198.51.100.1")))
        platform.prefs.setString("ports.Tokyo", "[\"wireguard udp 51820\",\"ssh tcp 22\",\"ssh2 tcp 8447\"]")
        var probed: List<String> = emptyList()
        s.probe = { host, ports, _ ->
            probed = ports.map { "$host ${it.vpn} ${it.port}" }
            ProbeReport(listOf(PortProbe("ssh", "tcp", 22, ProbeResult.Answered(40)), PortProbe("wireguard", "udp", 51820, ProbeResult.Answered(41))), "Wi-Fi", start)
        }
        s.live["Tokyo"]!!.checkReach()
        check("the ports, not the second SSH port", probed, listOf("198.51.100.1 wireguard 51820", "198.51.100.1 ssh 22"))
        check("shown (the VPNs' answer, not SSH's)", s.live["Tokyo"]!!.reach?.bestLatencyMs, 41)
        check("recorded for the report", s.reachChecks("Tokyo", 24 * 365 * 10).size, 1)
        check("the best server", s.bestServer?.server, "Tokyo")
    }

    @Test fun pausingSaysSo() = storeTest {
        val s = store()
        s.importExported(listOf(exported("Tokyo")))
        s.live["Tokyo"]!!.setPaused("tv", true)
        check("said", s.toast, "tv is paused: connected, but no internet.")
        check("the command, then the usage again", connector.opened[0].runs.filter { it.contains("vpn-usage") },
            listOf("sudo -n /usr/local/sbin/vpn-usage pause 'tv'", "sudo -n /usr/local/sbin/vpn-usage report"))
        advanceTimeBy(4_000); runCurrent()
        check("the message goes after a while", s.toast, null)
        connector.answers["vpn-usage resume"] = ok("", 127, "sudo: /usr/local/sbin/vpn-usage: command not found")
        s.live["Tokyo"]!!.setPaused("tv", false)
        check("older tools", s.toast, "Tokyo's tools are too old for this. Choose Set Up This Server… in its menu to update them.")
    }

    // MARK: the made-up servers

    @Test fun demoModeHasServersDevicesAndTraffic() = storeTest {
        DemoAnswers.reset()
        platform.prefs.setBool("lockEnabled", true)
        val s = store(demo = true)
        check("the demo servers", s.servers.map { it.name }, listOf("Tokyo", "Frankfurt", "Oregon"))
        check("never locked", s.locked, false)
        check("no keys", s.awsKey, null)
        s.becameActive()
        runCurrent()
        advanceTimeBy(10_000); runCurrent()
        val tokyo = s.live["Tokyo"]!!
        check("live", tokyo.link, ServerLive.Link.Live)
        check("its devices", tokyo.devices.size, 7)
        assertTrue(tokyo.onlineNames.containsAll(listOf("macbook-pro", "alex-iphone", "pixel-8")))
        assertTrue(tokyo.rates.values.any { it.down > 0 }, "speeds once the clock moved")
        check("a speed line", tokyo.history.size >= 3, true)
        assertNotNull(tokyo.usage)
        check("something paused", s.limitAttention.paused >= 1, true)
        check("nothing went over the network", connector.dials.isEmpty(), true)
        check("nothing saved", platform.prefs.string("servers"), null)

        s.refreshAllowance("Tokyo")
        check("an allowance", s.allowances["Tokyo"]?.allowanceGB, 2048.0)
        tokyo.checkReach()
        check("the ports' dots", tokyo.reach?.probes?.map { it.result.ok }, listOf(true, false, true))
        tokyo.runSpeed()
        check("a speed test", tokyo.speed?.rtt, 84)
        tokyo.check()
        check("a check", tokyo.lastCheck?.ip, "198.51.100.24")
        val extras = ServerExtras()
        extras.load("Tokyo", s)
        check("upkeep", extras.upkeep?.updates, 1)
        check("no second SSH port on Tokyo", extras.sshPort?.port, null)
        check("networks", extras.networks != null, true)
        check("profiles", Profiles.fetch("pixel-8", "Tokyo", s).map { it.label }.contains("WireGuard"), true)
        check("the report", s.loadReport("Tokyo", tokyo.ports).devices.isNotEmpty(), true)
        check("its checks", s.reachChecks("Tokyo").isNotEmpty(), true)
        DemoAnswers.reset()
    }

    @Test fun demoIsTheSameForTheSameClock() = storeTest {
        DemoAnswers.reset()
        val a = store(demo = true)
        a.becameActive(); runCurrent()
        val one = a.live["Frankfurt"]!!.let { Triple(it.onlineNames, it.usage?.usage, it.devices) }
        a.end()
        val b = store(demo = true)
        b.becameActive(); runCurrent()
        val two = b.live["Frankfurt"]!!.let { Triple(it.onlineNames, it.usage?.usage, it.devices) }
        check("the same", two, one)
    }
}
