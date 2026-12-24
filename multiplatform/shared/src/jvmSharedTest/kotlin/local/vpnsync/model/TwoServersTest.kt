package local.vpnsync.model

import java.time.Instant
import kotlin.test.Test
import local.vpnsync.model.TwoServers.State
import local.vpnsync.model.TwoServers.Way

/** Two Servers in a Row: what the two servers say put together, what is said of each way, and the sample. */
class TwoServersTest {
    private val now = Instant.ofEpochSecond(1_700_000_000)
    private val t = now.epochSecond
    private val mine = "RELAY\t51900\t198.51.100.77\t51820\tFrankfurt\nFIRST\tphone\tFrankfurt\nSECOND\tnas\tOregon\t198.51.100.140\t51901\t0\t${t - 500}\n"
    private fun there(where: String = "198.51.100.77\t51820", seen: Long = 0, has: Boolean = true) =
        "WHERE\t$where\n" + if (has) "SECOND\tphone\tTokyo\t198.51.100.24\t51900\t1\t$seen\n" else ""
    private fun join(exit: String?) = TwoServers.join(mine, "Tokyo", if (exit == null) emptyMap() else mapOf("Frankfurt" to exit)).way("phone")!!

    @Test fun joined() {
        check("ok", join(there(seen = t - 30)), Way("phone", "Tokyo", "Frankfurt", State.ok, now.minusSeconds(30)))
        check("never seen", join(there()).seen, null)
        check("gone", join(there(has = false)).state, State.gone)
        check("moved: address", join(there(where = "198.51.100.78\t51820")).state, State.moved)
        check("moved: port", join(there(where = "198.51.100.77\t51999")).state, State.moved)
        check("unknown", join(null).state, State.unknown)
        check("broken", listOf(State.ok, State.gone, State.moved, State.unknown).map { Way("a", "b", "c", it).broken }, listOf(false, true, true, false))
        check("the other way round", TwoServers.join(mine, "Tokyo", emptyMap()).way("nas"), Way("nas", "Oregon", "Tokyo", State.ok, now.minusSeconds(500)))
        check("which to ask", TwoServers.exits(mine + "FIRST\ttv\tFrankfurt\nFIRST\tpad\tOregon\n"), listOf("Frankfurt", "Oregon"))
        check("nothing", TwoServers.join("", "Tokyo", emptyMap()), TwoServers())
    }

    @Test fun said() {
        fun way(state: State, ago: Long? = null) = Way("phone", "Tokyo", "Frankfurt", state, ago?.let { now.minusSeconds(it) }).say(now)
        check("waiting", way(State.ok), "Send the setup link to finish")
        check("within 3 minutes", way(State.ok, 179), "Connected")
        check("at 3 minutes", way(State.ok, 180), "Last seen 3 minutes ago")
        check("broken", listOf(way(State.gone), way(State.moved), way(State.unknown)), listOf(
            "Frankfurt doesn't have it any more. Set it up again.", "Frankfurt has a new address or port. Set it up again.", "Frankfurt doesn't answer now"))
    }

    private fun server(name: String, host: String, lastIP: String? = null) =
        ServerConfig(name, host, "ubuntu", 22, hostKey = "ssh-ed25519 AAAA", lastIP = lastIP)

    @Test fun theNamesHere() {
        val here = listOf(server("Japan", "203.0.113.1"), server("Germany", "de.example.com", "203.0.113.2"), server("Oregon", "203.0.113.3"))
        val said = "RELAY\t51900\t203.0.113.2\t51820\tFrankfurt\nFIRST\tphone\tFrankfurt\nSECOND\tnas\tOsaka\t203.0.113.1\t51901\t0\t0\n"
        check("by the last IP and the host", TwoServers.localNames(said, here),
            "RELAY\t51900\t203.0.113.2\t51820\tGermany\nFIRST\tphone\tGermany\nSECOND\tnas\tJapan\t203.0.113.1\t51901\t0\t0\n")
        check("by the host", TwoServers.localNames("SECOND\ta\tb\tde.example.com\t1", here), "SECOND\ta\tGermany\tde.example.com\t1")
        check("by its dynamic DNS name", TwoServers.localNames("SECOND\ta\tb\tme.duckdns.org\t1", here, mapOf("Oregon" to "me.duckdns.org")),
            "SECOND\ta\tOregon\tme.duckdns.org\t1")
        check("a removed device's record too", TwoServers.localNames("LEFT\ta\tFrankfurt\t203.0.113.2", here), "LEFT\ta\tGermany\t203.0.113.2")
        check("no match stays", TwoServers.localNames("SECOND\ta\tb\t198.51.100.9\t1", here), "SECOND\ta\tb\t198.51.100.9\t1")
        // two of this app's servers at one address: the one of the same name stays
        val twice = listOf(server("A", "203.0.113.1"), server("B", "203.0.113.1"))
        check("the same name stays", TwoServers.localNames("RELAY\t1\t203.0.113.1\t2\tB", twice), "RELAY\t1\t203.0.113.1\t2\tB")
    }

    @Test fun suggested() {
        val all = listOf("Tokyo", "Osaka", "Frankfurt")
        check("the first other", TwoServers.suggested("Tokyo", all), "Osaka")
        check("another country first", TwoServers.suggested("Tokyo", all) { if (it == "Frankfurt") "DE" else "JP" }, "Frankfurt")
        check("none", TwoServers.suggested("Tokyo", listOf("Tokyo")), null)
    }

    @Test fun theSampleRemembers() {
        DemoAnswers.reset()
        fun run(server: String, words: String) = DemoAnswers.run(server, "sudo -n /usr/local/sbin/vpn-relay $words", now)
        fun all(server: String) = TwoServers.join(run(server, "status").text, server, listOf("Tokyo", "Frankfurt").associateWith {
            run(it, "where").text + "\n" + run(it, "status").text
        })
        check("to begin with", all("Tokyo"), TwoServers(listOf(Way("alex-iphone", "Tokyo", "Frankfurt", State.ok, now.minusSeconds(20)))))
        check("as the way out sees it", all("Frankfurt").way("alex-iphone")?.entry, "Tokyo")
        run("Tokyo", "pass 'pixel-8' 'Frankfurt' '198.51.100.77' '51820'")
        check("a new one waits", all("Tokyo").way("pixel-8"), Way("pixel-8", "Tokyo", "Frankfurt", State.ok))
        run("Tokyo", "unpass 'alex-iphone'")
        check("gone", all("Tokyo").ways.map { it.device }, listOf("pixel-8"))
        check("too old", run(DemoAnswers.oldTools, "status").tooOld("vpn-relay", "status"), true)
        DemoAnswers.reset()
    }
}
