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
